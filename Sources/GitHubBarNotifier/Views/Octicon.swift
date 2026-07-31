import SwiftUI
import AppKit

/// GitHub's own PR-state icons (github.com/primer/octicons, MIT licensed),
/// bundled as SVGs since SF Symbols has no equivalent set.
enum Octicon: String {
    case pullRequestOpen = "git-pull-request-16"
    case pullRequestDraft = "git-pull-request-draft-16"
    case merged = "git-merge-16"
    case pullRequestClosed = "git-pull-request-closed-16"

    @MainActor
    var image: Image {
        Image(nsImage: Self.cachedImage(named: rawValue))
    }

    /// GitHub's own state colors (Primer palette) — chosen deliberately over
    /// SwiftUI's system colors, whose purple and red read as too similar at
    /// small icon sizes.
    var tint: Color {
        switch self {
        case .pullRequestOpen:   Color(red: 0.102, green: 0.498, blue: 0.216)
        case .pullRequestDraft:  Color(red: 0.349, green: 0.388, blue: 0.431)
        case .merged:            Color(red: 0.510, green: 0.314, blue: 0.875)
        case .pullRequestClosed: Color(red: 0.812, green: 0.133, blue: 0.180)
        }
    }

    @MainActor
    private static var cache: [String: NSImage] = [:]

    /// Resolved via `Bundle.main.resourceURL` rather than the SwiftPM-generated
    /// `Bundle.module` accessor: that accessor looks for the resource bundle at
    /// the .app's top level (`Bundle.main.bundleURL`), which fails codesign's
    /// sealed-bundle check. The Makefile places the resource bundle in the
    /// standard Contents/Resources location instead.
    @MainActor
    private static func cachedImage(named name: String) -> NSImage {
        if let cached = cache[name] { return cached }
        guard let url = Bundle.main.resourceURL?
                .appendingPathComponent("GitHubBarNotifier_GitHubBarNotifier.bundle")
                .appendingPathComponent("Octicons")
                .appendingPathComponent("\(name).svg"),
              let loaded = NSImage(contentsOf: url) else {
            return NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: nil) ?? NSImage()
        }
        loaded.isTemplate = true
        cache[name] = loaded
        return loaded
    }
}

struct OcticonView: View {
    let octicon: Octicon

    var body: some View {
        octicon.image
            .resizable()
            .renderingMode(.template)
            .scaledToFit()
            .frame(width: 16, height: 16)
            .foregroundStyle(octicon.tint)
    }
}
