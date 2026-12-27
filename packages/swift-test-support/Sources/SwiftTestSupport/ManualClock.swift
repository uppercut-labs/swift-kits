import Foundation

/// A clock that moves only when the test moves it. It gives the date, the time that has passed, and a sleep.
///
/// Pass what the code under test asks for: `{ clock.now }`, `{ clock.seconds }` or `clock.sleep(for:)`.
///
/// The lock guards everything that changes, which is why the type can be shared between tasks.
public final class ManualClock: @unchecked Sendable {
    private struct Sleeper {
        let id: UUID
        let wakesAt: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock: NSLock = NSLock()
    private let start: Date
    private var passed: Duration = .zero
    private var sleeping: [Sleeper] = []

    /// The default start is 1 January 2027, 08:00 UTC.
    public init(start: Date = Date(timeIntervalSince1970: 1_798_790_400)) {
        self.start = start
    }

    /// The time that has passed since the start.
    public var elapsed: Duration { lock.withLock { () -> Duration in passed } }

    /// The time that has passed since the start, in seconds.
    public var seconds: TimeInterval { elapsed / .seconds(1) }

    /// The date on this clock.
    public var now: Date { start.addingTimeInterval(seconds) }

    /// How many tasks are asleep. Wait for one with `eventually` before moving the clock past the end of its sleep.
    public var sleepers: Int { lock.withLock { () -> Int in sleeping.count } }

    /// Moves the clock and wakes every task whose sleep is over, the earliest first.
    public func advance(by duration: Duration) -> Void {
        precondition(duration >= .zero, "A clock only moves forward. Make a second one for a clock that was set back.")
        let woken: [Sleeper] = lock.withLock { () -> [Sleeper] in
            passed += duration
            sleeping.sort { (first: Sleeper, second: Sleeper) -> Bool in first.wakesAt < second.wakesAt }
            let due: Int = sleeping.prefix { (sleeper: Sleeper) -> Bool in sleeper.wakesAt <= passed }.count
            defer { sleeping.removeFirst(due) }
            return Array(sleeping.prefix(due))
        }
        for sleeper: Sleeper in woken { sleeper.continuation.resume() }
    }

    /// Returns when the test has moved the clock by `duration`. Throws `CancellationError` when the task is cancelled,
    /// like `Task.sleep`.
    public func sleep(for duration: Duration) async throws -> Void {
        let id: UUID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) -> Void in
                let answer: Result<Void, any Error>? = lock.withLock { () -> Result<Void, any Error>? in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if duration <= .zero { return .success(()) }
                    sleeping.append(Sleeper(id: id, wakesAt: passed + duration, continuation: continuation))
                    return nil
                }
                if let answer: Result<Void, any Error> { continuation.resume(with: answer) }
            }
        } onCancel: {
            let cancelled: Sleeper? = lock.withLock { () -> Sleeper? in
                guard let index: Int = sleeping.firstIndex(where: { (sleeper: Sleeper) -> Bool in sleeper.id == id }) else {
                    return nil
                }
                return sleeping.remove(at: index)
            }
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }
}
