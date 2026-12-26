// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "now-playing-controls",
    platforms: [.iOS(.v18), .macOS(.v15), .tvOS(.v18)],
    products: [.library(name: "NowPlayingControls", targets: ["NowPlayingControls"])],
    targets: [
        .target(name: "NowPlayingControls"),
        .testTarget(name: "NowPlayingControlsTests", dependencies: ["NowPlayingControls"]),
    ]
)
