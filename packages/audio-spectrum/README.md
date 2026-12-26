# audio-spectrum

Bar heights for an audio visualizer, from the sound that is really playing. It has two parts that work separately: a tap that reads an `AVPlayer` item without touching its sound, and an analyzer that turns frames into bars.

Version 1.1.0. MIT licence.

## Install

```swift
.package(url: "https://github.com/uppercut-labs/swift-kits.git", from: "1.0.0"),
// in the target:
.product(name: "AudioSpectrum", package: "swift-kits"),
```

## Use it with AVPlayer

```swift
import AudioSpectrum

let tap = try PlayerAudioTap()
if let track = try await item.asset.loadTracks(withMediaType: .audio).first {
    item.audioMix = tap.audioMix(for: track)
}
tap.isAnalyzing = true          // off by default; turn it off when no visualizer is on screen

// Once per display frame, on the main thread:
var incoming = [Float](repeating: 0, count: 2_048)
let count = incoming.withUnsafeMutableBufferPointer { tap.read(into: $0) }
if count > 0 {
    window.removeFirst(count)   // `window` holds the newest 2,048 frames
    window.append(contentsOf: incoming[..<count])
    bars = analyzer.update(with: window)
} else {
    bars = analyzer.decay()
}
```

Make the analyzer once `tap.sampleRate` is known: `SpectrumAnalyzer(sampleRate: rate)`.

## Use it with AVAudioEngine

```swift
bars = analyzer.update(with: buffer.monoFrames(newest: 2_048))
```

The analyzer allocates, so call it outside a real-time render callback. An `installTap` block is not one.

## What it promises

- **The song doesn't change.** The tap hands the source buffers on untouched. A test plays 20 seconds through it and compares every sample bit for bit, with analysis on and off.
- **The audio thread never waits.** The tap's callback takes no lock and allocates nothing. It writes to a ring of atomics that drops its oldest frames when the reader falls behind.
- **It costs nothing when it's off.** With `isAnalyzing` off, the tap copies no audio.
- **The same frames give the same bars**, on every run.

Audio taps don't work on live HLS streams. That is a limit of the system, not of this package.

## API

| Name | What it is |
| --- | --- |
| `PlayerAudioTap(ringCapacity:)` | A tap for one player item. Throws when the system refuses one; play the item without it |
| `.audioMix(for:)`, `.isAnalyzing`, `.sampleRate`, `.read(into:)` | Attach it, switch it, and read the newest unread frames |
| `PlayerAudioTap.isAvailable()` | Whether this device can create a tap |
| `SpectrumAnalyzer(sampleRate:layout:)` | `.update(with:)`, `.decay()`, `.reset()`, `.bands`, `.decibels(of:)`, and `.magnitudes` for effects of your own such as beat detection |
| `SpectrumLayout` | Frame count, padding, band count, frequency range, floor, rise and fall. `.standard` is 24 bands from 40 Hz to 16 kHz over 2,048 frames |
| `AVAudioPCMBuffer.monoFrames(newest:)` | The newest frames, all channels averaged |

## License

MIT
