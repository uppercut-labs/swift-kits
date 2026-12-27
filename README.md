# swift-kits

Small, focused Swift packages from Uppercut Labs for apps that play sound, keep data in files or SQLite, and have tests. Each package is a library product of its own: an app builds only the ones it names. None of them depends on another package.

| Package | What it does |
| --- | --- |
| [`AudioSpectrum`](packages/audio-spectrum) | Reads the sound of an `AVPlayer` item while it plays without changing a sample of it, and turns the frames into log-spaced bar heights for a visualizer |
| [`NowPlayingControls`](packages/now-playing-controls) | Keeps the Lock Screen, Control Center, headphones and media keys in step with a player: publish one state, receive the commands that state allows |
| [`AudioSessionEvents`](packages/audio-session-events) | Reports interruptions and lost outputs as one enum on the main actor, on iOS, tvOS and visionOS, and stays quiet on the Mac |
| [`SQLiteSchemaLadder`](packages/sqlite-schema-ladder) | Brings an app's own SQLite file up to the newest schema when the app opens it, all steps or none, and refuses a file from a newer build or another app |
| [`SavedFiles`](packages/swift-saved-file) | Keeps one `Codable` value in one JSON file: written whole or not at all, with a backup it falls back to and a copy of any damaged file |
| [`SwiftTestSupport`](packages/swift-test-support) | For test targets: a wait that fails at the caller's line, a `URLSession` stub that belongs to one test, a gate, a clock moved by hand and a temporary folder |

Every package is at version 1.2.0. They run on iOS 18, macOS 15 and tvOS 18 or later, in the Swift 6 language mode, and are tested with Swift 6.4.2.

## Installing

Add the repository to `Package.swift` and name the products a target uses:

```swift
dependencies: [
    .package(url: "https://github.com/uppercut-labs/swift-kits.git", from: "1.0.0"),
],
targets: [
    .target(name: "Player", dependencies: [
        .product(name: "AudioSpectrum", package: "swift-kits"),
        .product(name: "NowPlayingControls", package: "swift-kits"),
    ]),
]
```

In Xcode, use File > Add Package Dependencies with the same address and pick the products.

## Working in this repo

You need a Mac with Xcode.

```sh
./tools/check.sh              # builds each package by itself, then runs every test on the Mac
./tools/check.sh --simulator  # runs the same tests on an iPhone simulator, where the audio session exists
```

Each package lives in `packages/<name>` with its own `Package.swift`, README, licence, sources and tests. SwiftPM reads only the manifest at a repository's root, so the root `Package.swift` lists every package again as a product. `check.sh` fails when one is missing there.

See [RELEASING.md](RELEASING.md) for how a version is released.

## License

MIT
