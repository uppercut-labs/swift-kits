// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "audio-session-events",
    platforms: [.iOS(.v18), .macOS(.v15), .tvOS(.v18)],
    products: [.library(name: "AudioSessionEvents", targets: ["AudioSessionEvents"])],
    targets: [
        .target(name: "AudioSessionEvents"),
        .testTarget(name: "AudioSessionEventsTests", dependencies: ["AudioSessionEvents"]),
    ]
)
