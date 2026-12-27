import Testing

/// How long to rest between two looks at a condition.
private let interval: Duration = .milliseconds(10)

/// Waits until `condition` holds, and stops the test at the caller's line when it does not hold within `timeout`.
///
/// The condition is looked at once before any waiting and once more after the time is up, so a slow machine that
/// oversleeps does not turn a condition that holds into a failure. It runs on the caller's actor, so a test on the
/// main actor can read a main actor model in it.
///
/// - Parameter what: What the test waits for, named in the failure, such as "the player started".
public func eventually(
    _ what: Comment = "the condition held",
    within timeout: Duration = .seconds(5),
    isolation: isolated (any Actor)? = #isolation,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async throws -> Bool
) async throws -> Void {
    let deadline: ContinuousClock.Instant = .now + timeout
    while true {
        let isLastLook: Bool = ContinuousClock.now >= deadline
        if try await condition() { return }
        if isLastLook { break }
        try await Task.sleep(for: interval)
    }
    // A failed requirement is one issue at the given line, and stops the test without adding a second one.
    let held: Bool = false
    try #require(held, "Still not after \(timeout): \(what)", sourceLocation: sourceLocation)
}

/// Waits until `read` gives a value and returns it. Fails like ``eventually(_:within:isolation:sourceLocation:_:)``.
public func eventualValue<Value>(
    _ what: Comment = "there was a value",
    within timeout: Duration = .seconds(5),
    isolation: isolated (any Actor)? = #isolation,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ read: () async throws -> Value?
) async throws -> Value {
    var found: Value?
    try await eventually(what, within: timeout, sourceLocation: sourceLocation) { () async throws -> Bool in
        found = try await read()
        return found != nil
    }
    return try #require(found, sourceLocation: sourceLocation)
}
