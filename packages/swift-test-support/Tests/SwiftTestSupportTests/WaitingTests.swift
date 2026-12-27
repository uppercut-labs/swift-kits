import Foundation
import Testing
import SwiftTestSupport

@MainActor private final class Player {
    var isPlaying: Bool = false
    var title: String?
}

@Suite struct WaitingTests {
    @Test @MainActor func seesAConditionThatHoldsLater() async throws -> Void {
        let player: Player = Player()
        let starting: Task<Void, any Error> = Task { @MainActor () async throws -> Void in
            try await Task.sleep(for: .milliseconds(50))
            player.isPlaying = true
            player.title = "Song"
        }
        try await eventually("the player started") { () -> Bool in player.isPlaying }
        let title: String = try await eventualValue { () -> String? in player.title }
        #expect(title == "Song")
        try await starting.value
    }

    @Test func looksOnceEvenWithNoTimeToWait() async throws -> Void {
        try await eventually(within: .zero) { () -> Bool in true }
    }

    @Test func looksAgainAfterTheTimeIsUp() async throws -> Void {
        // The first look takes longer than the whole wait, as on a machine that is busy.
        var looks: Int = 0
        try await eventually(within: .milliseconds(20)) { () async throws -> Bool in
            looks += 1
            if looks == 1 { try await Task.sleep(for: .milliseconds(60)) }
            return looks == 2
        }
        #expect(looks == 2)
    }

    @Test func stopsTheTestWithOneIssueAtTheCallersLine() async throws -> Void {
        var wentOn: Bool = false
        let line: Int = #line + 2
        try await withKnownIssue {
            try await eventually("the door opened", within: .milliseconds(30)) { () -> Bool in false }
            wentOn = true
        } matching: { (issue: Issue) -> Bool in
            // A second issue, or one at another line, does not match and fails this test.
            issue.sourceLocation?.line == line && issue.sourceLocation?.fileName == "WaitingTests.swift"
                && issue.comments.contains { (comment: Comment) -> Bool in comment.rawValue == "Still not after 0.03 seconds: the door opened" }
        }
        #expect(!wentOn)
    }

    @Test func passesOnAnErrorFromTheCondition() async -> Void {
        await #expect(throws: URLError.self) {
            try await eventually { () throws -> Bool in throw URLError(.badURL) }
        }
    }

    @Test func endsWithItsTask() async throws -> Void {
        let waiting: Task<Void, any Error> = Task { () async throws -> Void in
            try await eventually(within: .seconds(60)) { () -> Bool in false }
        }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }
}

@Suite struct GateTests {
    @Test func holdsEveryTaskUntilItOpens() async throws -> Void {
        let gate: Gate = Gate()
        let finished: Gate = Gate()
        let tasks: [Task<Void, Never>] = (0..<3).map { (_: Int) -> Task<Void, Never> in
            Task { () async -> Void in
                await gate.wait()
                finished.open()
            }
        }
        try await eventually("all three came") { () -> Bool in gate.arrivals == 3 }
        #expect(finished.arrivals == 0)
        let probe: Task<Void, Never> = Task { () async -> Void in await finished.wait() }
        try await eventually { () -> Bool in finished.arrivals == 1 }
        gate.open()
        for task: Task<Void, Never> in tasks { await task.value }
        await probe.value
        await gate.wait()
        #expect(gate.arrivals == 4)
    }

    @Test func aCancelledTaskStillWaits() async throws -> Void {
        let gate: Gate = Gate()
        let task: Task<Bool, Never> = Task { () async -> Bool in
            await gate.wait()
            return Task.isCancelled
        }
        try await eventually { () -> Bool in gate.arrivals == 1 }
        task.cancel()
        gate.open()
        #expect(await task.value)
    }
}

@Suite struct ManualClockTests {
    @Test func movesOnlyByHand() async throws -> Void {
        let start: Date = Date(timeIntervalSince1970: 1_000)
        let clock: ManualClock = ManualClock(start: start)
        try await Task.sleep(for: .milliseconds(20))
        #expect(clock.now == start && clock.elapsed == .zero)
        clock.advance(by: .milliseconds(1_500))
        #expect(clock.now == start.addingTimeInterval(1.5))
        #expect(clock.seconds == 1.5)
    }

    @Test func wakesASleepOnlyWhenItsTimeHasCome() async throws -> Void {
        let clock: ManualClock = ManualClock()
        let sleep: Task<TimeInterval, any Error> = Task { () async throws -> TimeInterval in
            try await clock.sleep(for: .seconds(10))
            return clock.seconds
        }
        try await eventually { () -> Bool in clock.sleepers == 1 }
        clock.advance(by: .seconds(9))
        #expect(clock.sleepers == 1)
        clock.advance(by: .seconds(1))
        #expect(try await sleep.value == 10)
        #expect(clock.sleepers == 0)
    }

    @Test func aCancelledSleepEndsLikeTaskSleep() async throws -> Void {
        let clock: ManualClock = ManualClock()
        let asleep: Task<Void, any Error> = Task { () async throws -> Void in try await clock.sleep(for: .seconds(1)) }
        try await eventually { () -> Bool in clock.sleepers == 1 }
        asleep.cancel()
        await #expect(throws: CancellationError.self) { try await asleep.value }
        #expect(clock.sleepers == 0)
        clock.advance(by: .seconds(2))
    }

    @Test func aSleepOfNothingReturnsAtOnce() async throws -> Void {
        try await ManualClock().sleep(for: .zero)
    }
}

@Suite struct TemporaryFolderTests {
    private struct Broken: Error {}

    @Test func isEmptyAndGoneAfterwards() throws -> Void {
        let folder: URL = try withTemporaryFolder { (folder: URL) throws -> URL in
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty)
            try Data("x".utf8).write(to: folder.appending(path: "file"))
            return folder
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
    }

    @Test @MainActor func isGoneAfterAnErrorInAsyncWork() async throws -> Void {
        var folder: URL?
        await #expect(throws: Broken.self) {
            try await withTemporaryFolder { (made: URL) async throws -> Void in
                folder = made
                try await Task.sleep(for: .milliseconds(1))
                throw Broken()
            }
        }
        let path: String = try #require(folder).path(percentEncoded: false)
        #expect(!FileManager.default.fileExists(atPath: path))
    }
}
