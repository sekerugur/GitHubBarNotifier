import Foundation
import SwiftUI

@MainActor
final class NotificationStore: ObservableObject {
    @Published private(set) var allNotifications: [GitHubNotification] = []
    @Published private(set) var muteRules: [MuteRule] = []
    @Published private(set) var lastError: String?
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var currentPollInterval: TimeInterval = 60
    @Published private(set) var hasPAT: Bool = false
    @Published private(set) var oauthState: OAuthFlowState = .idle
    @Published private(set) var prStatuses: [String: PullRequestStatus] = [:]
    /// True while refilling the list from deeper pages after a mark-done, so the
    /// UI can show a brief "loading more" indicator instead of a wholesale jump.
    @Published private(set) var isBackfilling = false
    /// True while a user-initiated forced refresh is in flight.
    @Published private(set) var isRefreshing = false
    /// When on, anything the list filters out is also marked done on GitHub, so
    /// the web inbox only holds what the app would actually show you.
    @Published private(set) var autoDoneHidden = false
    /// Progress of a "clear all" sweep marking the whole backlog done on GitHub.
    @Published private(set) var clearProgress: ClearProgress?

    private let github = GitHubClient()
    private let keychain = KeychainService()
    private let muteService = MuteListService()
    private let delivery = NotificationDelivery()
    private let oauth = GitHubOAuthService()
    private var oauthTask: Task<Void, Never>?

    private let deliveredUpdatedAtKey = "deliveredUpdatedAt"
    private let baselineKey = "hasSeededDeliveryBaseline"
    private let locallyDoneKey = "locallyDoneAt"
    private let clearedAtKey = "clearedAt"
    private let autoDoneHiddenKey = "autoDoneHidden"

    /// Guards the sweep so overlapping polls can't double-DELETE.
    private var isSweepingHidden = false

    /// How many items the list shows. We paginate the inbox until this many pass
    /// the filters, so a huge, mostly-muted/done inbox still fills the list rather
    /// than showing only whatever survived the newest page.
    private let visibleTarget = 20
    /// Safety cap on pagination (50 per page) so a pathological inbox can't spin.
    private let maxNotificationPages = 20
    /// Higher cap for the "clear all" sweep — it should cover the whole inbox,
    /// not just enough to fill the list.
    private let maxClearPages = 60

    private var pollTask: Task<Void, Never>?

    /// Cached PAT — read from Keychain once per launch to avoid the
    /// per-access permission prompt macOS shows for ad-hoc-signed binaries.
    private var cachedPAT: String?

    /// GitHub's `Last-Modified`, kept in memory only — its lifetime must match the
    /// (in-memory) notification list it validates. Persisting it across launches
    /// caused an empty list: a stored token would 304 with no cached body to show.
    private var lastModified: String?

    /// Threads the user marked "done", keyed by the notification's `updatedAt` at
    /// mark-time. GitHub's `all=true` fetch keeps returning done threads forever
    /// (there's no "read but not done" list mode), so this map is the only thing
    /// that hides them. Persisted and preserved across disconnect. An entry is
    /// cleared once its thread's `updatedAt` moves past our mark — i.e. new
    /// activity arrived and the thread should resurface.
    private var locallyDoneAt: [String: Date] = [:]

    /// The `updatedAt` each cached `prStatuses` entry was fetched for — lets us
    /// tell a stale cache from a fresh one without refetching every poll.
    private var prStatusUpdatedAt: [String: Date] = [:]

    /// Per-thread banner watermark: the `updatedAt` of the last event we
    /// delivered a native notification for. A thread fires again only when its
    /// `updatedAt` moves past this — so replies, reviews, and new comments each
    /// alert once, while re-fetches and 304s never re-fire. Persisted, and
    /// pruned each poll to currently-known threads.
    private var deliveredUpdatedAt: [String: Date] = [:]

    /// False until the first successful fetch after connecting records the
    /// existing inbox silently — so connecting with a backlog doesn't spray a
    /// banner per already-unread thread. Persisted; reset on (re)connect.
    private var hasSeededDeliveryBaseline: Bool = false

    init() {
        muteRules = muteService.load()
        cachedPAT = keychain.loadPAT()
        hasPAT = cachedPAT != nil
        locallyDoneAt = Self.loadDateMap(forKey: locallyDoneKey)
        // One-time migrations: retire `deliveredIDs` (old banner set, replaced by
        // the watermark), `locallyReadAt` (obsolete now that all=true returns read
        // threads directly), `lastModifiedHeader` (the Last-Modified token is
        // in-memory only), and `clearedAt` (a permanent timestamp floor that hid
        // every notification older than the last "clear all", including ones still
        // live in the GitHub inbox — replaced by per-thread ids in locallyDoneAt).
        UserDefaults.standard.removeObject(forKey: "deliveredIDs")
        UserDefaults.standard.removeObject(forKey: "locallyReadAt")
        UserDefaults.standard.removeObject(forKey: "lastModifiedHeader")
        UserDefaults.standard.removeObject(forKey: clearedAtKey)
        deliveredUpdatedAt = Self.loadDateMap(forKey: deliveredUpdatedAtKey)
        hasSeededDeliveryBaseline = UserDefaults.standard.bool(forKey: baselineKey)
        autoDoneHidden = UserDefaults.standard.bool(forKey: autoDoneHiddenKey)
        delivery.onOpen = { [weak self] id in self?.markRead(id) }
        Task { [weak self] in
            guard let self else { return }
            await self.delivery.requestAuthorization()
            if self.hasPAT {
                self.startPolling()
            }
        }
    }

    // MARK: - Derived state

    var visibleNotifications: [GitHubNotification] {
        Array(
            muteService.filter(allNotifications, rules: muteRules)
                .sorted {
                    // Newest first; break ties on id so bulk items sharing an
                    // updatedAt keep a stable order instead of shuffling per poll.
                    $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id > $1.id
                }
                .prefix(visibleTarget)
        )
    }

    var unreadCount: Int {
        visibleNotifications.filter(\.unread).count
    }

    // MARK: - PAT management

    func setPAT(_ token: String) throws {
        try keychain.savePAT(token)
        cachedPAT = token
        hasPAT = true
        // A new token means a (potentially) different inbox — reseed the banner
        // baseline so its existing unread threads don't all fire at once.
        deliveredUpdatedAt = [:]
        hasSeededDeliveryBaseline = false
        persistDateMap(deliveredUpdatedAt, forKey: deliveredUpdatedAtKey)
        UserDefaults.standard.set(false, forKey: baselineKey)
        startPolling()
    }

    func clearPAT() throws {
        try keychain.deletePAT()
        cachedPAT = nil
        hasPAT = false
        stopPolling()
        allNotifications = []
        // Reset delivery/polling caches — they're disposable and a reconnect
        // should re-baseline cleanly. But keep locallyDoneAt: it records the
        // user's own "done" actions (thread IDs are unique, so they can't collide
        // with a different account), and wiping it makes done threads resurface,
        // since GitHub's all=true fetch always returns them and only this map
        // hides them.
        deliveredUpdatedAt = [:]
        hasSeededDeliveryBaseline = false
        lastModified = nil
        UserDefaults.standard.removeObject(forKey: deliveredUpdatedAtKey)
        UserDefaults.standard.removeObject(forKey: baselineKey)
    }

    func testPAT(_ token: String) async throws -> String {
        try await github.testConnection(pat: token)
    }

    // MARK: - OAuth Device Flow

    func connectToGitHub() {
        oauthTask?.cancel()
        oauthState = .starting
        oauthTask = Task { [weak self] in
            guard let self else { return }
            do {
                let code = try await self.oauth.requestDeviceCode()
                let url = URL(string: code.verificationUri)
                    ?? URL(string: "https://github.com/login/device")!
                self.oauthState = .waiting(userCode: code.userCode, verificationURL: url)

                let token = try await self.oauth.pollForToken(
                    deviceCode: code.deviceCode,
                    interval: code.interval,
                    expiresIn: code.expiresIn
                )
                try self.setPAT(token)
                self.oauthState = .authorized
            } catch is CancellationError {
                self.oauthState = .idle
            } catch {
                self.oauthState = .failed(error.localizedDescription)
            }
        }
    }

    func cancelOAuth() {
        oauthTask?.cancel()
        oauthTask = nil
        oauthState = .idle
    }

    func dismissOAuthResult() {
        oauthState = .idle
    }

    // MARK: - Mute rules

    func mute(repoFullName: String) {
        guard !muteRules.contains(where: { $0.repoFullName == repoFullName }) else { return }
        muteRules.append(MuteRule(repoFullName: repoFullName,
                                  mode: .hidden,
                                  mutedAt: Date()))
        muteService.save(muteRules)
        // Newly muted repo — clean out what it already has, not just what arrives next.
        if autoDoneHidden { Task { [weak self] in await self?.sweepHiddenDone() } }
    }

    /// Turns the "clear hidden notifications on GitHub" behaviour on or off.
    /// Enabling sweeps the existing backlog immediately rather than waiting for
    /// the next notification to arrive.
    func setAutoDoneHidden(_ enabled: Bool) {
        autoDoneHidden = enabled
        UserDefaults.standard.set(enabled, forKey: autoDoneHiddenKey)
        if enabled { Task { [weak self] in await self?.sweepHiddenDone() } }
    }

    /// Marks everything the list filters out — muted repos and unwanted reasons
    /// alike — done on GitHub. If it never reaches the list, it's noise.
    ///
    /// Targets are the complement of the filter over `allNotifications`, which has
    /// already had `isSuppressed` applied, so anything swept on a previous pass is
    /// invisible here and won't be re-DELETEd. A thread only reappears if GitHub
    /// bumps its `updatedAt` past our mark, which means it genuinely came back.
    ///
    /// Note this is the filter *without* `visibleNotifications`' 20-item cap:
    /// items that pass the filter but sit below the fold are kept, since they'd
    /// surface as soon as the ones above them are cleared.
    private func sweepHiddenDone() async {
        guard autoDoneHidden, !isSweepingHidden, let pat = cachedPAT else { return }
        let keep = Set(muteService.filter(allNotifications, rules: muteRules).map(\.id))
        let targets = allNotifications.filter { !keep.contains($0.id) }
        guard !targets.isEmpty else { return }

        isSweepingHidden = true
        defer { isSweepingHidden = false }

        var cleaned: Set<String> = []
        var failed = 0
        for n in targets {
            do {
                try await github.markThreadDone(pat: pat, threadID: n.id)
                locallyDoneAt[n.id] = n.updatedAt
                cleaned.insert(n.id)
            } catch {
                failed += 1
            }
        }

        if !cleaned.isEmpty {
            persistDateMap(locallyDoneAt, forKey: locallyDoneKey)
            allNotifications.removeAll { cleaned.contains($0.id) }
        }
        if failed > 0 {
            lastError = "Couldn't clear \(failed) hidden notification\(failed == 1 ? "" : "s") on GitHub."
        }
    }

    func unmute(repoFullName: String) {
        muteRules.removeAll { $0.repoFullName == repoFullName }
        muteService.save(muteRules)
    }

    // MARK: - Polling loop

    func startPolling() {
        stopPolling()
        isRunning = true
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollOnce()
                let seconds = self.currentPollInterval
                let nanos = UInt64(max(60, seconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        isRunning = false
    }

    /// Forced refresh: skips the conditional request so GitHub must send a full
    /// body. Publishes `isRefreshing` so the button can show it actually ran —
    /// without that, a refresh that changes nothing is indistinguishable from a
    /// dead button.
    func refreshNow() {
        guard !isRefreshing else { return }
        Task { [weak self] in
            guard let self else { return }
            self.isRefreshing = true
            await self.pollOnce(force: true)
            self.isRefreshing = false
        }
    }

    // MARK: - Thread actions

    func markRead(_ id: String) {
        Task { [weak self] in
            guard let self, let pat = self.cachedPAT else { return }
            do {
                try await self.github.markThreadRead(pat: pat, threadID: id)
                // Optimistic: show it read immediately. The next poll confirms it
                // from the server — all=true returns the thread's real read state.
                self.allNotifications = self.allNotifications.map {
                    $0.id == id ? $0.markingRead() : $0
                }
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    func markDone(_ id: String) { markDone([id]) }

    func markDone(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let idSet = Set(ids)

        // 1. Remove from the list immediately so the UI updates in one clean step
        //    (no interleaving with network). `locallyDoneAt` keeps them hidden.
        for id in ids {
            let updatedAt = allNotifications.first(where: { $0.id == id })?.updatedAt ?? Date()
            locallyDoneAt[id] = updatedAt
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            allNotifications.removeAll { idSet.contains($0.id) }
        }
        persistDateMap(locallyDoneAt, forKey: locallyDoneKey)

        // 2. Send the DELETEs to GitHub in the background — the list doesn't wait.
        Task { [weak self] in
            guard let self, let pat = self.cachedPAT else { return }
            for id in ids {
                do { try await self.github.markThreadDone(pat: pat, threadID: id) }
                catch { self.lastError = error.localizedDescription }
            }
        }

        // 3. Smoothly refill toward the target from deeper pages.
        if visibleNotifications.count < visibleTarget { backfill() }
    }

    /// Tops the list back up to `visibleTarget` by pulling deeper pages in the
    /// background, then committing in one step. Publishes `isBackfilling` so the
    /// UI shows a "loading more" indicator meanwhile; if the inbox can't fill to
    /// the target, it just commits whatever it found and clears the flag.
    private func backfill() {
        guard let pat = cachedPAT, !isBackfilling else { return }
        isBackfilling = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isBackfilling = false }

            var combined = Dictionary(uniqueKeysWithValues: self.allNotifications.map { ($0.id, $0) })
            var page = 1
            var lastPageFull = true
            while self.visibleCount(Array(combined.values)) < self.visibleTarget,
                  lastPageFull, page <= self.maxNotificationPages {
                do {
                    let next = try await self.github.fetchNotificationsPage(pat: pat, page: page)
                    lastPageFull = next.count == 50
                    for n in next where !self.isSuppressed(n) {
                        combined[n.id] = n
                    }
                } catch {
                    self.lastError = error.localizedDescription
                    break
                }
                page += 1
            }
            // single commit → one smooth fill
            withAnimation(.easeInOut(duration: 0.2)) {
                self.allNotifications = Array(combined.values)
            }
            self.persistDateMap(self.locallyDoneAt, forKey: self.locallyDoneKey)
        }
    }

    // MARK: - Polling

    private func pollOnce(force: Bool = false) async {
        guard let pat = cachedPAT else { return }
        do {
            // Page 1 is a conditional request — a cheap "did anything change?"
            // probe. If nothing changed, keep the current list untouched.
            let first = try await github.fetchNotifications(pat: pat,
                                                            lastModified: force ? nil : lastModified)
            currentPollInterval = first.pollInterval
            if first.notModified {
                // The watermark we sent is still accurate — leave it alone.
                lastError = nil
                return
            }

            // The conditional request is a change *probe* only — never a data
            // source. GitHub treats If-Modified-Since on /notifications as a
            // filter as well as a cache validator: a conditional 200 returns just
            // the threads touched since that timestamp, not the whole inbox
            // (measured: 8 of 50). Merging that partial body would drop
            // everything older, and since marking a thread read doesn't bump its
            // updatedAt, read threads fall out of the window first — they'd
            // vanish from the list on every background poll and reappear on a
            // forced refresh. So on any change, refetch page 1 unconditionally.
            var fetched = force
                ? first.notifications          // already unconditional — reuse it
                : try await github.fetchNotificationsPage(pat: pat, page: 1)
            var lastPageFull = fetched.count == 50
            var page = 1
            var pageError: String?
            while lastPageFull, visibleCount(fetched) < visibleTarget, page < maxNotificationPages {
                page += 1
                do {
                    let next = try await github.fetchNotificationsPage(pat: pat, page: page)
                    fetched += next
                    lastPageFull = next.count == 50
                } catch {
                    // A deep page failing is no reason to throw away page 1 —
                    // show what we have and let the next poll try again.
                    pageError = error.localizedDescription
                    break
                }
            }

            mergeFetched(fetched)
            refreshPullRequestStatuses(for: allNotifications)
            deliverBanners(for: fetched)
            // Detached so a long run of DELETEs can't stall the poll loop.
            if autoDoneHidden { Task { [weak self] in await self?.sweepHiddenDone() } }

            // Only now is it safe to advance the watermark: it vouches for data
            // we have actually applied. Advancing it earlier meant any failure
            // between the fetch and the merge left GitHub answering 304 forever
            // against a list that never received the update — a permanent freeze
            // that only a forced refresh could break.
            if pageError == nil, let lm = first.lastModified { lastModified = lm }
            lastError = pageError
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Count of `fetched` that would actually appear in the list — mirrors
    /// `visibleNotifications`: drop locally-done threads, then apply reason/mute.
    private func visibleCount(_ fetched: [GitHubNotification]) -> Int {
        muteService.filter(fetched.filter { !isSuppressed($0) }, rules: muteRules).count
    }

    /// Whether a notification should be hidden from the list: marked done and not
    /// reactivated since. Identity-keyed on purpose — a timestamp floor would also
    /// swallow anything that arrives later carrying an older `updated_at`, and
    /// GitHub's inbox ordering is not strictly `updated_at`-descending.
    private func isSuppressed(_ n: GitHubNotification) -> Bool {
        if let doneAt = locallyDoneAt[n.id], n.updatedAt <= doneAt { return true }
        return false
    }

    /// One-tap "start fresh": mark the whole current backlog done on GitHub and
    /// clear it from the app. `all=true` keeps returning done threads for as long
    /// as GitHub retains them (~7 days), so each swept thread is recorded in
    /// `locallyDoneAt` to hide it meanwhile. Newer activity still comes through.
    func clearAll() {
        Task { [weak self] in await self?.sweepDone() }
    }

    /// Marks every thread currently in the inbox done on GitHub — the same DELETE
    /// as swipe/multi-select, applied across all pages. Only threads GitHub
    /// actually accepted are suppressed locally, so a failed sweep can't hide
    /// notifications that are still live in your inbox.
    private func sweepDone() async {
        guard let pat = cachedPAT else { return }
        var items: [GitHubNotification] = []
        var page = 1
        while page <= maxClearPages {
            do {
                let batch = try await github.fetchNotificationsPage(pat: pat, page: page)
                if batch.isEmpty { break }
                items += batch
                if batch.count < 50 { break }
                page += 1
            } catch {
                lastError = error.localizedDescription
                break
            }
        }
        guard !items.isEmpty else { return }

        clearProgress = ClearProgress(done: 0, total: items.count)
        var failed = 0
        for (i, n) in items.enumerated() {
            do {
                try await github.markThreadDone(pat: pat, threadID: n.id)
                locallyDoneAt[n.id] = n.updatedAt
            } catch {
                failed += 1
            }
            clearProgress = ClearProgress(done: i + 1, total: items.count)
        }
        clearProgress = nil
        persistDateMap(locallyDoneAt, forKey: locallyDoneKey)
        withAnimation(.easeInOut(duration: 0.2)) {
            allNotifications = allNotifications.filter { !isSuppressed($0) }
        }
        lastError = failed > 0
            ? "Couldn't clear \(failed) of \(items.count) notifications on GitHub."
            : nil
    }

    private func deliverBanners(for fetched: [GitHubNotification]) {
        // Same rules as the popover — deliver only what would be visible.
        let visibleIDs = Set(muteService.filter(fetched, rules: muteRules).map(\.id))

        if !hasSeededDeliveryBaseline {
            // First fetch after connecting: record the existing inbox as
            // already-seen so its backlog doesn't fire a banner storm.
            for n in fetched { deliveredUpdatedAt[n.id] = n.updatedAt }
            hasSeededDeliveryBaseline = true
            UserDefaults.standard.set(true, forKey: baselineKey)
        } else {
            for n in fetched where n.unread {
                // Fire once per *event*: only when this thread's activity is
                // newer than the last event we bannered for it.
                let lastSeen = deliveredUpdatedAt[n.id]
                guard lastSeen == nil || n.updatedAt > lastSeen! else { continue }
                if visibleIDs.contains(n.id) {
                    delivery.deliver(n)
                }
                // Advance the watermark even for filtered items, so unmuting
                // later doesn't refire events from while they were muted.
                deliveredUpdatedAt[n.id] = n.updatedAt
            }
        }

        // Bound storage to the threads we just saw.
        let currentIDs = Set(fetched.map(\.id))
        deliveredUpdatedAt = deliveredUpdatedAt.filter { currentIDs.contains($0.key) }
        persistDateMap(deliveredUpdatedAt, forKey: deliveredUpdatedAtKey)
    }

    /// Rebuilds the working set from a fresh `all=true` fetch, which is
    /// authoritative for the current inbox (unread + read, in recency order).
    /// The one local override: threads the user marked done are hidden — GitHub
    /// keeps returning them, so this map is the only thing suppressing them —
    /// unless new activity has bumped a thread's `updatedAt` past our mark, in
    /// which case the entry is cleared and the thread resurfaces.
    private func mergeFetched(_ fetched: [GitHubNotification]) {
        pruneStaleOverrides()
        allNotifications = fetched.filter { !isSuppressed($0) }
        persistDateMap(locallyDoneAt, forKey: locallyDoneKey)
    }

    /// Storage hygiene only — bounds how long a done thread's mark-time lingers
    /// in UserDefaults. GitHub drops threads from the `all=true` list after about
    /// a week, so past that an entry can never match anything again.
    private func pruneStaleOverrides() {
        let cutoff = Date().addingTimeInterval(-8 * 24 * 3600)
        locallyDoneAt = locallyDoneAt.filter { $0.value > cutoff }
    }

    private static func loadDateMap(forKey key: String) -> [String: Date] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Date]) ?? [:]
    }

    private func persistDateMap(_ map: [String: Date], forKey key: String) {
        UserDefaults.standard.set(map, forKey: key)
    }

    /// Fetches real PR state (draft/open/merged/closed) for any PR notification
    /// whose cached status is missing or stale (its `updatedAt` moved on).
    private func refreshPullRequestStatuses(for notifications: [GitHubNotification]) {
        guard let pat = cachedPAT else { return }
        for n in notifications {
            guard n.subject.type == "PullRequest",
                  let urlString = n.subject.url,
                  let url = URL(string: urlString),
                  prStatusUpdatedAt[n.id] != n.updatedAt else { continue }
            Task { [weak self] in
                guard let self else { return }
                guard let status = try? await self.github.fetchPullRequestStatus(pat: pat, apiURL: url) else { return }
                self.prStatuses[n.id] = status
                self.prStatusUpdatedAt[n.id] = n.updatedAt
            }
        }
    }
}

struct ClearProgress: Equatable {
    let done: Int
    let total: Int
}

enum OAuthFlowState: Equatable {
    case idle
    case starting
    case waiting(userCode: String, verificationURL: URL)
    case authorized
    case failed(String)
}
