import Foundation

/// Holds a stand-in in the middle of its work until the test lets it go on.
///
/// Any number of tasks can wait. Once opened, a gate stays open. Cancelling a waiting task does not open it, so a test
/// can check what an answer that comes after a cancellation does.
///
/// The lock guards everything that changes, which is why the type can be shared between tasks.
public final class Gate: @unchecked Sendable {
    private let lock: NSLock = NSLock()
    private var isOpen: Bool = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var count: Int = 0

    public init() {}

    /// How many times a task has come to the gate, whether or not it had to wait.
    public var arrivals: Int { lock.withLock { () -> Int in count } }

    /// Returns when the gate is open.
    public func wait() async -> Void {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) -> Void in
            let passes: Bool = lock.withLock { () -> Bool in
                count += 1
                if !isOpen { held.append(continuation) }
                return isOpen
            }
            if passes { continuation.resume() }
        }
    }

    /// Lets every waiting task go on, and every later one pass.
    public func open() -> Void {
        let released: [CheckedContinuation<Void, Never>] = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { held = [] }
            isOpen = true
            return held
        }
        for continuation: CheckedContinuation<Void, Never> in released { continuation.resume() }
    }
}
