import Foundation
#if os(iOS) || os(tvOS) || os(visionOS)
import AVFAudio
#endif

/// Something the system did to the app's sound that a player has to answer.
public enum AudioSessionEvent: Equatable, Sendable {
    /// A call, an alarm or another app took the sound. The system has already silenced this app: show it as paused.
    case interruptionBegan
    /// The interruption is over. Play again only when `shouldResume` is true and the app was playing before it.
    case interruptionEnded(shouldResume: Bool)
    /// The output in use went away: headphones unplugged, earbuds back in the case. Pause, so the speaker doesn't take over.
    case outputLost
}

/// Reports `AudioSessionEvent`s on the main actor for as long as it is kept.
///
/// The Mac has no audio session, so there it builds and stays quiet, and callers need no `#if`.
@MainActor
public final class AudioSessionObserver {
    // Written once in `init`; `deinit` only reads it.
    private nonisolated(unsafe) var tokens: [any NSObjectProtocol] = []

    /// - Parameter handle: called for each event until this observer is released. Capture `self` weakly in it.
    public init(_ handle: @escaping @MainActor (AudioSessionEvent) -> Void) {
        #if os(iOS) || os(tvOS) || os(visionOS)
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let event = AudioSessionEvent(note) else { return }
                MainActor.assumeIsolated { handle(event) }
            })
        }
        #endif
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}

#if os(iOS) || os(tvOS) || os(visionOS)
extension AudioSessionEvent {
    /// Nil for a notification that asks nothing of a player, such as a new output being connected.
    init?(_ note: Notification) {
        func value(_ key: String) -> UInt? { note.userInfo?[key] as? UInt }
        switch note.name {
        case AVAudioSession.interruptionNotification:
            switch value(AVAudioSessionInterruptionTypeKey).flatMap(AVAudioSession.InterruptionType.init) {
            case .began: self = .interruptionBegan
            case .ended:
                let options = AVAudioSession.InterruptionOptions(rawValue: value(AVAudioSessionInterruptionOptionKey) ?? 0)
                self = .interruptionEnded(shouldResume: options.contains(.shouldResume))
            default: return nil
            }
        case AVAudioSession.routeChangeNotification:
            guard value(AVAudioSessionRouteChangeReasonKey) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return nil }
            self = .outputLost
        default: return nil
        }
    }
}
#endif
