import Foundation
import MediaPlayer
import Testing
@testable import NowPlayingControls

/// The system's command and info centers are process-wide, so these run one at a time.
@MainActor @Suite(.serialized) struct SystemPlaybackControlsTests {
    private final class Player {
        var received: [PlaybackCommand] = []
        var accepts = true
    }

    private let center = MPRemoteCommandCenter.shared()
    private var info: [String: Any]? { MPNowPlayingInfoCenter.default().nowPlayingInfo }

    private func song(elapsed: TimeInterval = 12, playing: Bool = true, artwork: URL? = nil) -> NowPlayingState {
        NowPlayingState(title: "Song", artist: "Artist", artworkURL: artwork, timeline: .track(elapsed: elapsed, duration: 200),
                        isPlaying: playing, canGoToNext: true, canGoToPrevious: true, isShuffled: true, repeatMode: .one)
    }

    private func controls(_ player: Player = Player(), artwork: @escaping @MainActor (URL) async -> ArtworkImage? = { _ in nil }) -> SystemPlaybackControls {
        SystemPlaybackControls(loadArtwork: artwork) { player.received.append($0); return player.accepts }
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func aSongShowsItsDetailsAndTurnsItsControlsOn() {
        let controls = controls()
        #expect(!center.playCommand.isEnabled && !center.nextTrackCommand.isEnabled, "nothing is published yet")
        controls.publish(song())
        #expect(info?[MPMediaItemPropertyTitle] as? String == "Song")
        #expect(info?[MPMediaItemPropertyArtist] as? String == "Artist")
        #expect(info?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 12)
        #expect(info?[MPMediaItemPropertyPlaybackDuration] as? Double == 200)
        #expect(info?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.nextTrackCommand,
                        center.previousTrackCommand, center.changePlaybackPositionCommand] { #expect(command.isEnabled) }
        #expect(center.changeShuffleModeCommand.isEnabled && center.changeShuffleModeCommand.currentShuffleType == .items)
        #expect(center.changeRepeatModeCommand.isEnabled && center.changeRepeatModeCommand.currentRepeatType == .one)
        controls.publish(song(playing: false))
        #expect(info?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        #expect(center.playCommand.isEnabled, "a paused song can be played")
    }

    @Test func aLiveStreamOffersOnlyPlayAndPause() {
        let controls = controls()
        controls.publish(song())
        controls.publish(NowPlayingState(title: "Station", artist: "Live", timeline: .live, isPlaying: true))
        #expect(info?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool == true)
        #expect(info?[MPNowPlayingInfoPropertyElapsedPlaybackTime] == nil)
        #expect(center.playCommand.isEnabled && center.pauseCommand.isEnabled)
        for command in [center.nextTrackCommand, center.previousTrackCommand, center.changePlaybackPositionCommand,
                        center.changeShuffleModeCommand, center.changeRepeatModeCommand] { #expect(!command.isEnabled) }
    }

    @Test func onlyAllowedCommandsReachThePlayer() {
        let player = Player()
        let controls = controls(player)
        #expect(controls.receive(.play) == .noActionableNowPlayingItem, "nothing is published yet")
        controls.publish(NowPlayingState(title: "Station", artist: "Live", timeline: .live, isPlaying: true))
        #expect(controls.receive(.next) == .noActionableNowPlayingItem)
        #expect(controls.receive(.seek(to: 5)) == .noActionableNowPlayingItem)
        #expect(controls.receive(.pause) == .success)
        controls.publish(song())
        #expect(controls.receive(.seek(to: 5)) == .success)
        #expect(controls.receive(.setRepeatMode(.all)) == .success)
        #expect(player.received == [.pause, .seek(to: 5), .setRepeatMode(.all)])
        player.accepts = false
        #expect(controls.receive(.next) == .noActionableNowPlayingItem)
    }

    @Test func nothingLoadedClearsTheControls() {
        let controls = controls()
        controls.publish(song())
        controls.publish(nil)
        #expect(info == nil)
        #expect(!center.playCommand.isEnabled && !center.changeShuffleModeCommand.isEnabled)
    }

    @Test func detachingLeavesTheControlsToSomeoneElse() {
        let controls = controls()
        controls.publish(song())
        controls.detach()
        #expect(info == nil)
        controls.publish(song())
        #expect(info == nil, "a detached object must not publish over the next owner")
    }

    @Test func aCoverIsFetchedOnceAndOnlyShownForItsSong() async throws {
        let first = URL(filePath: "/covers/first.png"), second = URL(filePath: "/covers/second.png")
        var asked: [URL] = []
        var waiting: [URL: CheckedContinuation<ArtworkImage?, Never>] = [:]
        let controls = controls(artwork: { url in
            asked.append(url)
            return await withCheckedContinuation { waiting[url] = $0 }
        })
        controls.publish(song(artwork: first))
        controls.publish(song(elapsed: 13, artwork: first))
        try await eventually { waiting[first] != nil }
        controls.publish(song(artwork: second))
        try await eventually { waiting[second] != nil }
        #expect(asked == [first, second])
        // The first cover arrives after its song is gone.
        waiting[first]?.resume(returning: ArtworkImage())
        try await Task.sleep(for: .milliseconds(50))
        #expect(info?[MPMediaItemPropertyArtwork] == nil)
        waiting[second]?.resume(returning: ArtworkImage())
        try await eventually { info?[MPMediaItemPropertyArtwork] != nil }
        let elapsed = try #require(info?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double)
        #expect(elapsed > 12.04, "the late cover put the scrubber back to \(elapsed)")
    }

    @Test func aCoverThatFailedIsAskedForAgainByTheNextSong() async throws {
        let cover = URL(filePath: "/covers/album.png")
        var asked = 0
        let controls = controls(artwork: { _ in asked += 1; return nil })
        controls.publish(song(artwork: cover))
        try await eventually { asked == 1 }
        controls.publish(song(elapsed: 13, artwork: cover))
        try await Task.sleep(for: .milliseconds(50))
        #expect(asked == 1, "the same song must not ask on every update")
        var next = song(artwork: cover)
        next.title = "Next song"
        controls.publish(next)
        try await eventually { asked == 2 }
    }

    @Test func timeMovesOnlyWhilePlayingAndStopsAtTheEnd() {
        #expect(song(elapsed: 10).advanced(by: 5).timeline == .track(elapsed: 15, duration: 200))
        #expect(song(elapsed: 10, playing: false).advanced(by: 5).timeline == .track(elapsed: 10, duration: 200))
        #expect(song(elapsed: 198).advanced(by: 5).timeline == .track(elapsed: 200, duration: 200))
    }

    @Test func repeatModesMatchTheSystem() {
        for mode in NowPlayingState.RepeatMode.allCases { #expect(NowPlayingState.RepeatMode(mode.systemType) == mode) }
    }
}
