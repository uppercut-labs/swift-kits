// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "sqlite-schema-ladder",
    platforms: [.iOS(.v18), .macOS(.v15), .tvOS(.v18)],
    products: [.library(name: "SQLiteSchemaLadder", targets: ["SQLiteSchemaLadder"])],
    targets: [
        .target(name: "SQLiteSchemaLadder"),
        .testTarget(name: "SQLiteSchemaLadderTests", dependencies: ["SQLiteSchemaLadder"]),
    ]
)
