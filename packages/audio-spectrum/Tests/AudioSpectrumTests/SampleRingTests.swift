import Foundation
import Synchronization
import Testing
@testable import AudioSpectrum

private func write(_ ring: SampleRing, _ values: some Sequence<Int>) {
    let samples = values.map(Float.init)
    samples.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: $0.count) }
}

private func read(_ ring: SampleRing, upTo count: Int) -> [Int] {
    var buffer = [Float](repeating: -1, count: count)
    let got = buffer.withUnsafeMutableBufferPointer { ring.read(into: $0) }
    return buffer[0..<got].map { Int($0) }
}

/// State shared by the writer and reader threads.
private final class Race: Sendable {
    let stop = Atomic<Bool>(false)
    let written = Atomic<Int>(0)
}

/// The sequence the writer writes: frame `n` holds `n` modulo 2^24, which a Float holds exactly.
private let wrap = 1 << 24

@Suite struct SampleRingTests {
    @Test func fullRingDropsOldestAndNeverBlocks() {
        let ring = SampleRing(capacity: 8)
        #expect(ring.capacity == 8)
        // Twelve frames into eight slots: the four oldest are gone, the rest come back in order.
        write(ring, 1...12)
        #expect(read(ring, upTo: 16) == Array(5...12))
        #expect(read(ring, upTo: 16).isEmpty, "Frames are read once")
        write(ring, 13...15)
        #expect(read(ring, upTo: 16) == [13, 14, 15])
        // One write longer than the ring keeps only its newest frames.
        write(ring, 100..<120)
        #expect(read(ring, upTo: 16) == Array(112..<120))
        // A reader with less room takes the newest frames and drops the older unread ones.
        write(ring, 200..<206)
        #expect(read(ring, upTo: 3) == [203, 204, 205])
        #expect(read(ring, upTo: 16).isEmpty)
        // With no reader at all, a million writes finish and the newest frames are there. The limit is for a writer that
        // waits: a shared machine's simulator needs several seconds.
        let clock = ContinuousClock()
        let started = clock.now
        for chunk in 0..<10_000 { write(ring, (chunk * 100)..<(chunk * 100 + 100)) }
        #expect(clock.now - started < .seconds(60))
        #expect(read(ring, upTo: 16) == Array(999_992..<1_000_000))
        #expect(ring.totalWritten == 12 + 3 + 20 + 6 + 1_000_000)
    }

    @Test func concurrentWriteAndReadStayConsistent() async throws {
        let ring = SampleRing(capacity: 512)
        let race = Race()
        let writer = Thread {
            var next = 0
            var chunk = [Float](repeating: 0, count: 700)
            var size = 1
            while !race.stop.load(ordering: .relaxed) {
                // Sizes from 37 to 700 frames, some longer than the ring.
                size = size % 700 + 37
                let count = min(size, chunk.count)
                for index in 0..<count { chunk[index] = Float((next + index) % wrap) }
                chunk.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: count) }
                next += count
                race.written.store(next, ordering: .relaxed)
                // A short pause between writes keeps the sequence from wrapping between two reads.
                usleep(20)
            }
        }
        writer.start()

        var buffer = [Float](repeating: 0, count: 300)
        var last: Int?
        var reads = 0, frames = 0, problems: [String] = []
        let clock = ContinuousClock()
        let end = clock.now + .seconds(3)
        while clock.now < end {
            let got = buffer.withUnsafeMutableBufferPointer { ring.read(into: $0) }
            guard got > 0 else { continue }
            reads += 1
            frames += got
            let values = buffer[0..<got].map { Int($0) }
            // Every frame within one read follows the one before it.
            for index in 1..<values.count where values[index] != (values[index - 1] + 1) % wrap {
                problems.append("read \(reads): \(values[index - 1]) then \(values[index])")
                break
            }
            // Across reads frames only move forward (drops are allowed, repeats and going back are not).
            if let last {
                let step = (values[0] - last + wrap) % wrap
                if step == 0 || step > wrap / 2 { problems.append("read \(reads) started at \(values[0]) after \(last)") }
            }
            last = values[got - 1]
            if problems.count > 5 { break }
        }
        race.stop.store(true, ordering: .relaxed)
        while !writer.isFinished { try await Task.sleep(for: .milliseconds(5)) }
        #expect(problems.isEmpty, "\(problems)")
        #expect(reads > 50, "Only \(reads) reads in 3 s")
        #expect(frames > 0 && frames <= race.written.load(ordering: .relaxed))
    }
}
