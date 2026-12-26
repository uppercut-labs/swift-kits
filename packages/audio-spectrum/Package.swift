// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "audio-spectrum",
    platforms: [.iOS(.v18), .macOS(.v15), .tvOS(.v18)],
    products: [.library(name: "AudioSpectrum", targets: ["AudioSpectrum"])],
    targets: [
        .target(name: "AudioSpectrum"),
        .testTarget(name: "AudioSpectrumTests", dependencies: ["AudioSpectrum"]),
    ]
)
