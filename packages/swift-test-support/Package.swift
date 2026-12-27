// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "swift-test-support",
    platforms: [.iOS(.v18), .macOS(.v15), .tvOS(.v18)],
    products: [.library(name: "SwiftTestSupport", targets: ["SwiftTestSupport"])],
    targets: [
        .target(name: "SwiftTestSupport"),
        .testTarget(name: "SwiftTestSupportTests", dependencies: ["SwiftTestSupport"]),
    ]
)
