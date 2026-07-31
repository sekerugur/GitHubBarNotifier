import Foundation

final class MuteListService {
    /// Reasons we want to hear about at all. Anything else is dropped.
    static let allowedReasons: Set<String> = [
        "review_requested",
        "team_mention",
        "author",
        "comment",
        "mention",
        "assign",
        "security_alert"
    ]

    /// Reasons that break through per-repo mute: things aimed at you personally
    /// rather than at the repo or a team. Muting a repo silences its team-wide
    /// churn (`review_requested`, `team_mention`, `security_alert`) while threads
    /// you're actually part of still come through.
    ///
    /// `comment` is broader than it sounds: GitHub's notification threads are
    /// per-PR, not per-comment, so it means "you commented here once" and delivers
    /// *all* later activity on that thread — not just replies to you.
    static let breakthroughReasons: Set<String> = [
        "mention",
        "author",
        "assign",
        "comment"
    ]

    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init() {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("GitHubBarNotifier", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.fileURL = base.appendingPathComponent("mute-rules.json")

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    func load() -> [MuteRule] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? decoder.decode([MuteRule].self, from: data)) ?? []
    }

    func save(_ rules: [MuteRule]) {
        guard let data = try? encoder.encode(rules) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Apply reason allowlist + per-repo mute (with mention-breakthrough).
    func filter(_ notifications: [GitHubNotification], rules: [MuteRule]) -> [GitHubNotification] {
        let mutedRepos = Set(rules.filter { $0.mode == .hidden }.map(\.repoFullName))
        return notifications.filter { n in
            guard Self.allowedReasons.contains(n.reason) else { return false }
            if mutedRepos.contains(n.repository.fullName) {
                return Self.breakthroughReasons.contains(n.reason)
            }
            return true
        }
    }
}
