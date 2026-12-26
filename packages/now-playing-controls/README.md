# now-playing-controls

Keeps the system's playback controls in step with your player: the Lock Screen, Control Center, the Dynamic Island, headphone buttons and the Mac's media keys. You publish one value that says what is playing. The package turns the right controls on and sends you the commands.

Version 1.1.0. MIT licence.

## Install

```swift
.package(url: "https://github.com/uppercut-labs/swift-kits.git", from: "1.0.0"),
// in the target:
.product(name: "NowPlayingControls", package: "swift-kits"),
```

## Use

```swift
import NowPlayingControls

let controls = SystemPlaybackControls { [weak player] command in
    guard let player else { return false }
    switch command {
    case .play: player.play()
    case .pause: player.pause()
    case .togglePlayPause: player.toggle()
    case .next: player.next()
    case .previous: player.previous()
    case .seek(let seconds): player.seek(to: seconds)
    case .setShuffled(let on): player.isShuffled = on
    case .setRepeatMode(let mode): player.repeatMode = mode
    }
    return true
}

// Whenever the player changes:
controls.publish(NowPlayingState(
    title: song.title, artist: song.artist, artworkURL: song.cover,
    timeline: .track(elapsed: player.position, duration: song.duration), isPlaying: player.isPlaying,
    canGoToNext: true, canGoToPrevious: true, isShuffled: player.isShuffled, repeatMode: player.repeatMode))

// Nothing loaded:
controls.publish(nil)
```

A live stream uses `timeline: .live` and leaves the rest out, which turns off the scrubber, next, previous, shuffle and repeat.

## What it takes care of

- A control is on only when the published state allows it, and a command for one that is off never reaches your player.
- A paused song keeps its Play button. The controls go away only when you publish nil.
- Each cover is fetched once per song, and one that failed is tried again by the next song. One that arrives after its song is gone isn't shown, and a slow one doesn't pull the scrubber back.
- Its command handlers are removed when it is released or detached, and no one else's are.

Pass `loadArtwork:` to use your own image cache. The default reads web and file addresses.

The system has one set of controls per app, so keep one `SystemPlaybackControls` at a time. `detach()` hands them to something else, such as iOS 27's `MediaSession`.

The system reads these controls only while your app has an active audio session with a playback category, which is yours to set.

## License

MIT
