import Foundation
import Testing
@testable import AudioSessionEvents
#if os(iOS) || os(tvOS) || os(visionOS)
import AVFAudio

/// The notifications are process-wide, so these run one at a time.
@MainActor @Suite(.serialized) struct AudioSessionEventsTests {
    private final class Log { var events: [AudioSessionEvent] = [] }

    private func interrupt(_ type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions? = nil) {
        var info: [String: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
        if let options { info[AVAudioSessionInterruptionOptionKey] = options.rawValue }
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: info)
    }

    private func changeRoute(_ reason: AVAudioSession.RouteChangeReason) {
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil,
                                        userInfo: [AVAudioSessionRouteChangeReasonKey: reason.rawValue])
    }

    @Test func reportsWhatAPlayerMustAnswer() {
        let log = Log()
        let observer = AudioSessionObserver { log.events.append($0) }
        interrupt(.began)
        interrupt(.ended, options: .shouldResume)
        interrupt(.ended)
        changeRoute(.oldDeviceUnavailable)
        withExtendedLifetime(observer) {}
        #expect(log.events == [.interruptionBegan, .interruptionEnded(shouldResume: true), .interruptionEnded(shouldResume: false), .outputLost])
    }

    @Test func ignoresNewOutputsAndMalformedNotes() {
        let log = Log()
        let observer = AudioSessionObserver { log.events.append($0) }
        changeRoute(.newDeviceAvailable)
        changeRoute(.categoryChange)
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil)
        withExtendedLifetime(observer) {}
        #expect(log.events.isEmpty)
    }

    @Test func stopsWhenReleased() {
        let log = Log()
        var observer: AudioSessionObserver? = AudioSessionObserver { log.events.append($0) }
        #expect(observer != nil)
        observer = nil
        interrupt(.began)
        #expect(log.events.isEmpty)
    }
}
#else
@MainActor @Suite struct AudioSessionEventsTests {
    @Test func theMacObserverStaysQuiet() {
        var events: [AudioSessionEvent] = []
        let observer = AudioSessionObserver { events.append($0) }
        NotificationCenter.default.post(name: Notification.Name("AVAudioSessionInterruptionNotification"), object: nil)
        withExtendedLifetime(observer) {}
        #expect(events.isEmpty)
    }
}
#endif
