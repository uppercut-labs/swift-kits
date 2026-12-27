import SwiftTestSupport
import Testing
import XCTest

/// The helpers in an XCTest case, where a wait that fails ends the test.
final class XCTestTests: XCTestCase {
    func testAWaitThatHoldsPasses() async throws -> Void {
        try await eventually { () -> Bool in true }
    }

    // From Swift 6.4 on, XCTest itself counts the failed wait as a failure of this test, whatever the test does with
    // the error, so there is no way left to expect one here.
    #if compiler(<6.4)
    func testAWaitThatFailsThrows() async -> Void {
        do {
            try await eventually(within: .milliseconds(20)) { () -> Bool in false }
            XCTFail("eventually returned")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
    }
    #endif
}
