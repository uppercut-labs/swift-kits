import Synchronization

/// A single-producer, single-consumer ring of mono samples between a tap's audio thread and the main thread.
/// Neither side ever waits for the other: a full ring drops its oldest frames, so the writer never blocks, and
/// the reader skips anything the writer overwrote while it copied.
///
/// Every slot is a relaxed atomic, so a sample read while the writer overwrites it is never a data race, and indices only
/// grow. The writer announces how far it is about to write (`claimed`) before it touches a slot and publishes the frames once
/// written (`written`); a reader checks `claimed` after copying to know which of its frames were overwritten meanwhile.
/// Nothing here allocates, locks or calls into the Objective-C or Swift concurrency runtimes after `init`.
final class SampleRing: @unchecked Sendable {
    /// Slots, a power of two.
    let capacity: Int
    private let mask: Int
    private let slots: UnsafeMutablePointer<Atomic<UInt32>>
    /// Frames written so far, published after their slots are stored. Only the writer stores it.
    private let written = Atomic<Int>(0)
    /// The end of the frames the writer is storing now, announced before it overwrites a slot. Only the writer stores it.
    private let claimed = Atomic<Int>(0)
    /// Frames the reader has taken or skipped. Only the reader touches it.
    private let consumed = Atomic<Int>(0)

    /// `capacity` rounds up to a power of two.
    init(capacity: Int) {
        var size = 1
        while size < max(1, capacity) { size <<= 1 }
        self.capacity = size
        mask = size - 1
        slots = .allocate(capacity: size)
        for index in 0..<size { (slots + index).initialize(to: Atomic(0)) }
    }

    deinit {
        slots.deinitialize(count: capacity)
        slots.deallocate()
    }

    /// Frames written since the ring was made, including any dropped.
    var totalWritten: Int { written.load(ordering: .acquiring) }

    /// Writer side (the audio thread). Appends `count` samples; when that's more than the ring holds, only the newest fit.
    func write(_ samples: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        let start = written.load(ordering: .relaxed)
        let end = start + count
        claimed.store(end, ordering: .relaxed)
        atomicMemoryFence(ordering: .releasing)
        let skipped = max(0, count - capacity)
        for offset in skipped..<count {
            slots[(start + offset) & mask].store(samples[offset].bitPattern, ordering: .relaxed)
        }
        written.store(end, ordering: .releasing)
    }

    /// Reader side (the main thread). Copies the newest frames not read yet into `destination`, oldest first, and returns how
    /// many. Older unread frames that don't fit, or that the writer overwrote before or during the copy, are dropped.
    func read(into destination: UnsafeMutableBufferPointer<Float>) -> Int {
        guard let base = destination.baseAddress, !destination.isEmpty else { return 0 }
        let end = written.load(ordering: .acquiring)
        let start = max(consumed.load(ordering: .relaxed), end - capacity, end - destination.count)
        consumed.store(end, ordering: .relaxed)
        guard end > start else { return 0 }
        for index in start..<end {
            base[index - start] = Float(bitPattern: slots[index & mask].load(ordering: .relaxed))
        }
        atomicMemoryFence(ordering: .acquiring)
        // A frame below `claimed - capacity` may have been overwritten while it was copied: drop it, keep the rest in order.
        let firstIntact = min(end, max(start, claimed.load(ordering: .relaxed) - capacity))
        let lost = firstIntact - start
        let kept = end - firstIntact
        if lost > 0 {
            for index in 0..<kept { base[index] = base[index + lost] }
        }
        return kept
    }
}
