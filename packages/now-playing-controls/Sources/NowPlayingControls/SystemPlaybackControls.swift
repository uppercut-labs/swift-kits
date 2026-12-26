import MediaPlayer
#if canImport(UIKit)
import UIKit
public typealias ArtworkImage = UIImage
#else
import AppKit
public typealias ArtworkImage = NSImage
#endif

/// Keeps the system's playback controls in step with the app's player.
///
/// Publish a `NowPlayingState` whenever the player changes, and nil when nothing is loaded. Only controls the state allows
/// are on; a command that arrives for one that is off is refused before it reaches the app. The system has one set of
/// controls per app, so keep one of these at a time.
@MainActor
public final class SystemPlaybackControls {
    private let loadArtwork: @MainActor (URL) async -> ArtworkImage?
    private let perform: @MainActor (PlaybackCommand) -> Bool
    // Changed only on the main actor; `deinit` reads it when nothing else can.
    private nonisolated(unsafe) var targets: [(command: MPRemoteCommand, token: Any)] = []
    private var published: (state: NowPlayingState, at: ContinuousClock.Instant)?
    private var artwork: (url: URL, item: MPMediaItemArtwork)?
    /// The song and cover last asked for. A cover that fails is asked for again when the next song needs it.
    private var requestedArtwork: (song: [String], url: URL)?

    /// - Parameters:
    ///   - loadArtwork: fetches a cover, from the app's own cache if it has one.
    ///   - perform: carries out a command and returns whether what's playing took it. Capture the player weakly.
    public init(
        loadArtwork: @escaping @MainActor (URL) async -> ArtworkImage? = SystemPlaybackControls.readArtwork,
        perform: @escaping @MainActor (PlaybackCommand) -> Bool
    ) {
        self.loadArtwork = loadArtwork
        self.perform = perform
        let center = MPRemoteCommandCenter.shared()
        register(center.playCommand) { _ in .play }
        register(center.pauseCommand) { _ in .pause }
        register(center.togglePlayPauseCommand) { _ in .togglePlayPause }
        register(center.nextTrackCommand) { _ in .next }
        register(center.previousTrackCommand) { _ in .previous }
        register(center.changePlaybackPositionCommand) { ($0 as? MPChangePlaybackPositionCommandEvent).map { .seek(to: $0.positionTime) } }
        register(center.changeShuffleModeCommand) { ($0 as? MPChangeShuffleModeCommandEvent).map { .setShuffled($0.shuffleType != .off) } }
        register(center.changeRepeatModeCommand) { ($0 as? MPChangeRepeatModeCommandEvent).map { .setRepeatMode(.init($0.repeatType)) } }
        for unused in [center.skipForwardCommand, center.skipBackwardCommand, center.seekForwardCommand, center.seekBackwardCommand,
                       center.changePlaybackRateCommand, center.likeCommand, center.dislikeCommand, center.bookmarkCommand] {
            unused.isEnabled = false
        }
        enableCommands(for: nil)
    }

    deinit { for target in targets { target.command.removeTarget(target.token) } }

    /// Shows `state`, or clears the controls when it is nil. Cheap enough to call on every player change.
    public func publish(_ state: NowPlayingState?) {
        guard !targets.isEmpty else { return }
        published = state.map { ($0, .now) }
        enableCommands(for: state)
        let center = MPNowPlayingInfoCenter.default()
        guard let state else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        let song = [state.title, state.artist]
        if let wanted = state.artworkURL, artwork?.url != wanted, requestedArtwork.map({ $0 == (song, wanted) }) != true {
            fetchArtwork(wanted, for: song)
        }
        show(state)
        center.playbackState = state.isPlaying ? .playing : .paused
    }

    /// Hands the system controls back for good, for example to another player in the same app. Publishing after this does
    /// nothing.
    public func detach() {
        for target in targets { target.command.removeTarget(target.token) }
        targets = []
        published = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
    }

    /// Reads a cover from a web or file address.
    public static func readArtwork(_ url: URL) async -> ArtworkImage? {
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return ArtworkImage(data: data)
    }

    /// Runs a command the published state allows and refuses any other.
    func receive(_ command: PlaybackCommand) -> MPRemoteCommandHandlerStatus {
        guard let state = published?.state, state.allows(command) else { return .noActionableNowPlayingItem }
        return perform(command) ? .success : .noActionableNowPlayingItem
    }

    private func register(_ command: MPRemoteCommand, _ read: @escaping @MainActor (MPRemoteCommandEvent) -> PlaybackCommand?) {
        // MediaPlayer delivers remote commands on the main thread.
        let token = command.addTarget { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let command = read(event) else { return .commandFailed }
                return self.receive(command)
            }
        }
        targets.append((command, token))
    }

    private func enableCommands(for state: NowPlayingState?) {
        let center = MPRemoteCommandCenter.shared()
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand] { command.isEnabled = state != nil }
        center.nextTrackCommand.isEnabled = state?.allows(.next) ?? false
        center.previousTrackCommand.isEnabled = state?.allows(.previous) ?? false
        center.changePlaybackPositionCommand.isEnabled = state?.allows(.seek(to: 0)) ?? false
        center.changeShuffleModeCommand.isEnabled = state?.isShuffled != nil
        center.changeRepeatModeCommand.isEnabled = state?.repeatMode != nil
        // The queue shuffles songs, so on is `.items`; a remote may ask for `.collections`, which also means on.
        center.changeShuffleModeCommand.currentShuffleType = state?.isShuffled == true ? .items : .off
        center.changeRepeatModeCommand.currentRepeatType = (state?.repeatMode ?? .off).systemType
    }

    private func show(_ state: NowPlayingState) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: state.title,
            MPMediaItemPropertyArtist: state.artist,
            MPNowPlayingInfoPropertyPlaybackRate: state.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        switch state.timeline {
        case .live: info[MPNowPlayingInfoPropertyIsLiveStream] = true
        case .track(let elapsed, let duration):
            info[MPNowPlayingInfoPropertyIsLiveStream] = false
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let artwork, artwork.url == state.artworkURL { info[MPMediaItemPropertyArtwork] = artwork.item }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func fetchArtwork(_ url: URL, for song: [String]) {
        requestedArtwork = (song, url)
        Task { [weak self, loadArtwork] in
            guard let image = await loadArtwork(url), let self, self.requestedArtwork?.url == url else { return }
            self.artwork = (url, Self.item(for: image))
            // Shown at the position the song has reached by now, so a slow cover doesn't pull the scrubber back.
            guard let (state, at) = self.published, state.artworkURL == url else { return }
            self.show(state.advanced(by: at.duration(to: .now) / .seconds(1)))
        }
    }

    /// MediaPlayer calls the artwork handler on its own queue, so it can't be isolated to the main actor.
    private nonisolated static func item(for image: ArtworkImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}

extension NowPlayingState {
    func allows(_ command: PlaybackCommand) -> Bool {
        switch command {
        case .play, .pause, .togglePlayPause: true
        case .next: canGoToNext
        case .previous: canGoToPrevious
        case .seek: timeline != .live
        case .setShuffled: isShuffled != nil
        case .setRepeatMode: repeatMode != nil
        }
    }
}

extension NowPlayingState.RepeatMode {
    init(_ type: MPRepeatType) {
        switch type {
        case .one: self = .one
        case .all: self = .all
        default: self = .off
        }
    }

    var systemType: MPRepeatType {
        switch self {
        case .off: .off
        case .one: .one
        case .all: .all
        }
    }
}
