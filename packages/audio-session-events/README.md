# audio-session-events

Tells a player about the two things the system does to its sound that it must answer: interruptions, such as a call or an alarm, and an output that goes away, such as unplugged headphones.

Version 1.1.1. MIT licence.

## Install

```swift
.package(url: "https://github.com/uppercut-labs/swift-kits.git", from: "1.0.0"),
// in the target:
.product(name: "AudioSessionEvents", package: "swift-kits"),
```

## Use

```swift
import AudioSessionEvents

observer = AudioSessionObserver { [weak self] event in
    switch event {
    case .interruptionBegan: self?.pauseForInterruption()
    case .interruptionEnded(let shouldResume): if shouldResume { self?.resumeIfItWasPlaying() }
    case .outputLost: self?.pause()
    }
}
```

Events arrive on the main actor for as long as you keep the observer. Release it to stop.

It replaces two notification observers and the casting out of `userInfo` that every player repeats. Route changes that ask nothing of a player, such as headphones being plugged in, are not reported. The Mac has no audio session: there the same code builds and reports nothing, so you need no `#if`.

It doesn't set the session's category or activate it.

## License

MIT
