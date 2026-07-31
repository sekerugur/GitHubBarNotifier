import Foundation

struct PollResult {
    let notifications: [GitHubNotification]
    let lastModified: String?
    let pollInterval: TimeInterval
    let notModified: Bool
}

enum GitHubClientError: Error, LocalizedError {
    case badResponse
    case httpStatus(Int, String)

    var errorDescription: String? {
        switch self {
        case .badResponse: return "Bad response from GitHub."
        case .httpStatus(let code, let body):
            return "GitHub returned HTTP \(code). \(body.prefix(200))"
        }
    }
}

final class GitHubClient {
    private let session: URLSession
    private let base = URL(string: "https://api.github.com")!
    private let decoder: JSONDecoder

    /// A session with HTTP caching switched off.
    ///
    /// `URLSession.shared` is backed by `URLCache.shared`, and GitHub sends
    /// `Cache-Control: private, max-age=60` on /notifications — so the shared
    /// session stores the response and revalidates it behind our back. When the
    /// server answers 304 to *that* revalidation, URLSession returns the cached
    /// body under status 200, which our own `If-Modified-Since` handling reads as
    /// a fresh page. Two conditional-request layers can't share one request: the
    /// app then serves days-old notifications with no error and no way out, since
    /// a forced refresh only drops our header, not the cache.
    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }

    init(session: URLSession? = nil) {
        self.session = session ?? Self.makeSession()
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        self.decoder = d
    }

    func fetchNotifications(pat: String, lastModified: String?) async throws -> PollResult {
        // `all=true` returns read-but-not-done threads too, so the list mirrors
        // github.com/notifications instead of vanishing items the moment they're
        // read anywhere (e.g. opening the PR auto-marks its notification read).
        // This is page 1 only, sent as a conditional request — a cheap "did
        // anything change?" probe. The caller paginates further via
        // `fetchNotificationsPage` when it needs more to fill the list.
        var req = URLRequest(url: notificationsURL(page: 1))
        req.setValue("Bearer \(pat)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let lastModified {
            req.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubClientError.badResponse }

        // Respect GitHub's guidance; enforce a 60s floor.
        let advertised = http.value(forHTTPHeaderField: "X-Poll-Interval").flatMap { Double($0) } ?? 60
        let interval = max(60, advertised)
        let lm = http.value(forHTTPHeaderField: "Last-Modified")

        if http.statusCode == 304 {
            return PollResult(notifications: [],
                              lastModified: lm,
                              pollInterval: interval,
                              notModified: true)
        }

        guard (200..<300).contains(http.statusCode) else {
            throw GitHubClientError.httpStatus(http.statusCode,
                                               String(data: data, encoding: .utf8) ?? "")
        }

        let notes = try decoder.decode([GitHubNotification].self, from: data)
        return PollResult(notifications: notes,
                          lastModified: lm,
                          pollInterval: interval,
                          notModified: false)
    }

    /// Fetches one page (max 50, newest first) of the `all=true` list. No
    /// conditional headers — used to paginate past page 1 once the caller knows
    /// something changed and needs more items to fill the list. Returns an empty
    /// array once paging past the end.
    func fetchNotificationsPage(pat: String, page: Int) async throws -> [GitHubNotification] {
        var req = URLRequest(url: notificationsURL(page: page))
        req.setValue("Bearer \(pat)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubClientError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubClientError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return try decoder.decode([GitHubNotification].self, from: data)
    }

    private func notificationsURL(page: Int) -> URL {
        var comps = URLComponents(url: base.appendingPathComponent("notifications"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "all", value: "true"),
            URLQueryItem(name: "per_page", value: "50"),
            URLQueryItem(name: "page", value: String(page)),
        ]
        return comps.url!
    }

    /// PATCH /notifications/threads/{id} — marks a thread read (still visible on GitHub, just not unread).
    func markThreadRead(pat: String, threadID: String) async throws {
        try await threadAction(pat: pat, threadID: threadID, method: "PATCH")
    }

    /// DELETE /notifications/threads/{id} — marks a thread "done" (archived out of the inbox).
    func markThreadDone(pat: String, threadID: String) async throws {
        try await threadAction(pat: pat, threadID: threadID, method: "DELETE")
    }

    private func threadAction(pat: String, threadID: String, method: String) async throws {
        var req = URLRequest(url: base.appendingPathComponent("notifications")
            .appendingPathComponent("threads")
            .appendingPathComponent(threadID))
        req.httpMethod = method
        req.setValue("Bearer \(pat)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubClientError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubClientError.httpStatus(http.statusCode,
                                               String(data: data, encoding: .utf8) ?? "")
        }
    }

    /// Fetches a PR's real state — the notifications payload only has the subject
    /// URL, not whether it's draft/open/merged/closed.
    func fetchPullRequestStatus(pat: String, apiURL: URL) async throws -> PullRequestStatus {
        var req = URLRequest(url: apiURL)
        req.setValue("Bearer \(pat)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubClientError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubClientError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        // `draft` stays true on a closed-while-still-draft PR, so state/merged
        // must be checked first or a closed draft shows as draft.
        let detail = try decoder.decode(PullRequestDetail.self, from: data)
        if detail.merged { return .merged }
        if detail.state == "closed" { return .closed }
        return detail.draft ? .draft : .open
    }

    private struct PullRequestDetail: Decodable {
        let state: String
        let merged: Bool
        let draft: Bool
    }

    /// GET /user — used by "Test connection" to verify the PAT works.
    func testConnection(pat: String) async throws -> String {
        var req = URLRequest(url: base.appendingPathComponent("user"))
        req.setValue("Bearer \(pat)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubClientError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubClientError.httpStatus(http.statusCode,
                                               String(data: data, encoding: .utf8) ?? "")
        }
        struct User: Decodable { let login: String }
        return try JSONDecoder().decode(User.self, from: data).login
    }
}
