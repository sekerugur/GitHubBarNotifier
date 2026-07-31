import Foundation

struct GitHubNotification: Identifiable, Codable, Equatable {
    let id: String
    let repository: Repository
    let subject: Subject
    let reason: String
    let updatedAt: Date
    let unread: Bool

    enum CodingKeys: String, CodingKey {
        case id, repository, subject, reason, unread
        case updatedAt = "updated_at"
    }
}

struct Repository: Codable, Equatable {
    let fullName: String

    enum CodingKeys: String, CodingKey {
        case fullName = "full_name"
    }
}

struct Subject: Codable, Equatable {
    let title: String
    let url: String?
    let type: String
}

enum PullRequestStatus: Equatable {
    case draft, open, merged, closed
}

extension GitHubNotification {
    /// A copy of this notification displayed as read, used for threads we've
    /// marked read locally but keep showing in the list (only `markDone`
    /// removes a row entirely).
    func markingRead() -> GitHubNotification {
        GitHubNotification(id: id, repository: repository, subject: subject,
                           reason: reason, updatedAt: updatedAt, unread: false)
    }

    /// Identifies a single *event* on this thread (thread id + the moment it was
    /// last updated), as opposed to `id`, which is stable for the whole thread.
    /// Used to de-duplicate banner delivery and to key each OS notification so
    /// consecutive events on the same thread show as distinct banners.
    var deliveryEventID: String {
        "\(id)@\(updatedAt.timeIntervalSince1970)"
    }

    /// Translates a subject API URL into a GitHub web URL.
    /// e.g. https://api.github.com/repos/O/R/issues/12 -> https://github.com/O/R/issues/12
    /// (pulls -> pull). Falls back to the repo's notifications page.
    var webURL: URL? {
        guard let apiURLString = subject.url,
              let apiURL = URL(string: apiURLString) else {
            return URL(string: "https://github.com/\(repository.fullName)/notifications")
        }
        let comps = apiURL.pathComponents
        guard comps.count >= 5, comps[1] == "repos" else {
            return URL(string: "https://github.com/\(repository.fullName)")
        }
        let owner = comps[2]
        let repo = comps[3]
        var kind = comps[4]
        if kind == "pulls" { kind = "pull" }
        let rest = comps.dropFirst(5).joined(separator: "/")
        var path = "/\(owner)/\(repo)/\(kind)"
        if !rest.isEmpty { path += "/\(rest)" }
        return URL(string: "https://github.com\(path)")
    }
}
