// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GitHubBarNotifier",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "GitHubBarNotifier",
            path: "Sources/GitHubBarNotifier",
            resources: [.copy("Resources/Octicons")]
        )
    ]
)
