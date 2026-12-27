# swift-test-support

The small helpers that Swift tests write again and again: a wait that fails at the caller's line, a `URLSession` stub that belongs to one test, a gate, a clock moved by hand, and a temporary folder.

Version 1.2.0. MIT licence.

## Install

```swift
.package(url: "https://github.com/uppercut-labs/swift-kits.git", from: "1.2.0"),
// in the test target:
.product(name: "SwiftTestSupport", package: "swift-kits"),
```

Add it to test targets only: it links Swift Testing. Beside that it needs Foundation.

## Use

```swift
import Foundation
import SwiftTestSupport
import Testing

@Test @MainActor func aLateAnswerDoesNotReplaceANewerSearch() async throws -> Void {
    let gate: Gate = Gate()
    let stub: StubSession = StubSession { (request: StubRequest) async -> StubResponse in
        if request.query("q") == "old" { await gate.wait() }
        return .json(#"{"name":"\#(request.query("q") ?? "")"}"#)
    }
    let search: CardSearch = CardSearch(session: stub.session)
    search.start("old")
    try await eventually("the first request is out") { () -> Bool in gate.arrivals == 1 }
    search.start("new")
    try await eventually("the new card shows") { () -> Bool in search.name == "new" }
    gate.open()
    #expect(stub.requests.count == 2)
}
```

A wait that runs out of time stops the test at the line that waited:

```text
WaitingTests.swift:43:33: Expectation failed: held
↳ Still not after 0.03 seconds: the door opened
```

| Name | What it does |
| --- | --- |
| `eventually(what, within:) { condition }` | Waits until the condition holds, 5 seconds at most. It looks once more after the time is up |
| `eventualValue(what, within:) { read }` | Waits until `read` gives a value, and returns it |
| `StubSession(configuration:) { request in response }` | A `session` whose requests all go to the function. `requests` holds what it got, in order |
| `StubRequest` | `urlRequest`, `body`, `method`, `path`, `query(name)`, `header(name)` |
| `StubResponse` | `.json(text, status:)`, or status, headers, body `parts` and an `ending`: `finished`, `stalled` or `failed(URLError)` |
| `Gate()` | `wait()` holds a stand-in until `open()`. `arrivals` counts who came |
| `ManualClock(start:)` | `now`, `elapsed`, `seconds`, `sleep(for:)` and `advance(by:)`. `sleepers` counts who is asleep |
| `withTemporaryFolder { folder in }` | An empty folder, deleted afterwards, also after an error |

## Rules it keeps

- A failed wait is one issue, at the caller's line, and the test stops there. A cancelled wait throws `CancellationError`.
- The condition runs on the caller's actor, so a test on the main actor reads its model directly.
- Every stub has a protocol class of its own. Nothing is shared through a static, so tests with stubs run side by side.
- A body sent as a stream is read, so an empty `body` means that nothing was sent. `URLSession` turns `httpBody` into a stream, which is why a check on `httpBody` alone passes whatever was sent.
- A gate opened once stays open, and any number of tasks can wait. Cancelling a task doesn't open it.

## Limits

- In an XCTest case, also `import Testing`, which the default line argument needs. A wait that fails ends the test. From Swift 6.4 on, which is Xcode 27, XCTest shows it at the caller's line, and a test that catches the error fails all the same. Before that XCTest shows the error alone, with the line somewhere in its text.
- A condition that never returns can't be timed out. Give such a test a `.timeLimit`.
- Code that uses `URLSession.shared` can't be stubbed. Give it a session.
- A 3xx answer is given to the caller as it is. The stub follows no redirects.
- What a stub's function captures is kept until the test process ends.
- On a Mac or an iPhone the address of a temporary folder starts with `/var`, and a listing of it by address says `/private/var`. Compare names, or list by path.
