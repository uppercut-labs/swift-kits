// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "swift-saved-file",
    platforms: [.iOS(.v18), .macOS(.v15), .tvOS(.v18)],
    products: [.library(name: "SavedFiles", targets: ["SavedFiles"])],
    targets: [
        .target(name: "SavedFiles"),
        .testTarget(name: "SavedFilesTests", dependencies: ["SavedFiles"]),
    ]
)
