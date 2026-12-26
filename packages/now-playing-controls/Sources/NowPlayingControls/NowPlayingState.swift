import Foundation

/// What is playing and what the listener may do with it, as the Lock Screen, Control Center, headphones and media keys
/// should show it.
public struct NowPlayingState: Equatable, Sendable {
    public enum Timeline: Equatable, Sendable {
        /// A stream with no beginning or end: no scrubber, and seeking is off.
        case live
        /// Seconds as the listener hears them. Without a duration the scrubber has no end.
        case track(elapsed: TimeInterval, duration: TimeInterval?)
    }

    public enum RepeatMode: CaseIterable, Sendable { case off, one, all }

    public var title: String
    public var artist: String
    public var artworkURL: URL?
    public var timeline: Timeline
    public var isPlaying: Bool
    public var canGoToNext: Bool
    public var canGoToPrevious: Bool
    /// Nil when what's playing can't be shuffled, which turns the control off.
    public var isShuffled: Bool?
    /// Nil when what's playing can't repeat, which turns the control off.
    public var repeatMode: RepeatMode?

    public init(
        title: String, artist: String, artworkURL: URL? = nil, timeline: Timeline, isPlaying: Bool,
        canGoToNext: Bool = false, canGoToPrevious: Bool = false, isShuffled: Bool? = nil, repeatMode: RepeatMode? = nil
    ) {
        self.title = title
        self.artist = artist
        self.artworkURL = artworkURL
        self.timeline = timeline
        self.isPlaying = isPlaying
        self.canGoToNext = canGoToNext
        self.canGoToPrevious = canGoToPrevious
        self.isShuffled = isShuffled
        self.repeatMode = repeatMode
    }

    /// The same state `seconds` later: a playing track has moved on, and stops at its end.
    func advanced(by seconds: TimeInterval) -> NowPlayingState {
        guard isPlaying, case .track(let elapsed, let duration) = timeline else { return self }
        var later = self
        later.timeline = .track(elapsed: min(elapsed + max(0, seconds), duration ?? .infinity), duration: duration)
        return later
    }
}

/// Something the listener asked for from outside the app.
public enum PlaybackCommand: Equatable, Sendable {
    case play, pause, togglePlayPause, next, previous
    /// A position on the scale of `NowPlayingState.Timeline.track`.
    case seek(to: TimeInterval)
    case setShuffled(Bool)
    case setRepeatMode(NowPlayingState.RepeatMode)
}
