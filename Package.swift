// swift-tools-version: 6.0
import PackageDescription

/// Folder and module of every package. SwiftPM reads only the manifest at a repository's root, so this one offers each
/// package as its own library product. An app builds only the products it names.
let kits = [
    ("audio-session-events", "AudioSessionEvents"),
    ("audio-spectrum", "AudioSpectrum"),
    ("now-playing-controls", "NowPlayingControls"),
    ("sqlite-schema-ladder", "SQLiteSchemaLadder"),
    ("swift-saved-file", "SavedFiles"),
    ("swift-test-support", "SwiftTestSupport"),
]

let package = Package(
    name: "swift-kits",
    platforms: [.iOS(.v18), .macOS(.v15), .tvOS(.v18)],
    products: kits.map { .library(name: $0.1, targets: [$0.1]) },
    targets: kits.flatMap { folder, module -> [Target] in
        [
            .target(name: module, path: "packages/\(folder)/Sources/\(module)"),
            .testTarget(name: "\(module)Tests", dependencies: [.target(name: module)], path: "packages/\(folder)/Tests/\(module)Tests"),
        ]
    }
)
