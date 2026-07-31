import Foundation

enum MuteMode: String, Codable {
    case hidden
    // Reserved for later: badgedOnly, separateSection.
}

struct MuteRule: Codable, Equatable, Identifiable {
    let repoFullName: String
    let mode: MuteMode
    let mutedAt: Date

    var id: String { repoFullName }
}
