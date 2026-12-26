import AVFoundation
import MediaToolbox
import Synchronization

/// Reads the sound of an `AVPlayer` item while it plays, without changing a sample of it.
///
/// Put `audioMix(for:)` on the player item, then call `read(into:)` once per display frame. It is an `MTAudioProcessingTap`
/// that hands the source audio on untouched. Only while `isAnalyzing` is on does it also copy a mono mix of each buffer into
/// a preallocated ring for the main thread. Live HLS streams don't support audio taps: use it on file-based items.
///
/// The process callback runs on the audio thread. It allocates nothing, takes no lock, logs nothing, and calls neither Swift
/// concurrency nor Objective-C: it reaches its `TapState` through the tap's storage pointer without retaining it, and touches
/// only atomics and fixed buffers there.
public final class PlayerAudioTap {
    public struct CreationError: Error, Equatable {
        public let status: OSStatus
        public init(status: OSStatus) { self.status = status }
    }

    let state: TapState
    let tap: MTAudioProcessingTap

    /// Creates a tap for one player item. `ringCapacity` is how many unread frames it keeps, rounded up to a power of two.
    /// Throws when the system refuses one; play the item without it.
    public init(ringCapacity: Int = 16_384) throws {
        let state = TapState(ringCapacity: ringCapacity)
        // The tap owns this reference: its init callback stores it and its finalize callback releases it.
        let owned = Unmanaged.passRetained(state)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: owned.toOpaque(),
            init: tapInit, finalize: tapFinalize, prepare: tapPrepare, unprepare: tapUnprepare, process: tapProcess
        )
        var created: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &created)
        guard status == noErr, let created else {
            // No tap object means no finalize call to balance the retain.
            if created == nil { owned.release() }
            throw CreationError(status: status)
        }
        self.state = state
        tap = created
    }

    /// Whether this device can create a tap at all: makes one and lets it go.
    public static func isAvailable() -> Bool { (try? PlayerAudioTap(ringCapacity: 16)) != nil }

    /// Off, the tap passes the audio through and does nothing else.
    public var isAnalyzing: Bool {
        get { state.isAnalyzing.load(ordering: .relaxed) }
        set { state.isAnalyzing.store(newValue, ordering: .relaxed) }
    }

    /// The tapped audio's sample rate, once the player has prepared the tap.
    public var sampleRate: Double? {
        let bits = state.sampleRateBits.load(ordering: .acquiring)
        return bits == 0 ? nil : Double(bitPattern: bits)
    }

    /// Frames copied for analysis since the tap was made.
    var framesCaptured: Int { state.ring.totalWritten }

    /// The audio mix that puts this tap on `track`.
    public func audioMix(for track: AVAssetTrack) -> AVAudioMix {
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    /// Copies the newest frames not read yet into `buffer`, oldest first, and returns how many. Older unread frames that
    /// don't fit are dropped. Call it from one thread.
    public func read(into buffer: UnsafeMutableBufferPointer<Float>) -> Int { state.ring.read(into: buffer) }
}

/// What one tap shares between the main thread and the audio thread: atomics and buffers fixed at creation.
final class TapState: @unchecked Sendable {
    /// Frames mixed per pass; longer buffers are handled in several passes.
    static let scratchFrames = 4_096

    let ring: SampleRing
    let isAnalyzing = Atomic<Bool>(false)
    /// The processing format's sample rate as bits, 0 until the tap is prepared.
    let sampleRateBits = Atomic<UInt64>(0)
    /// Whether the processing format is 32-bit float, the only one analyzed. Any other format still passes straight through.
    let isFloat = Atomic<Bool>(false)
    private let scratch: UnsafeMutablePointer<Float>

    init(ringCapacity: Int) {
        ring = SampleRing(capacity: ringCapacity)
        scratch = .allocate(capacity: Self.scratchFrames)
        scratch.initialize(repeating: 0, count: Self.scratchFrames)
    }

    deinit { scratch.deallocate() }

    /// Audio thread: records the processing format.
    func prepare(_ format: AudioStreamBasicDescription) {
        let float = format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        isFloat.store(float, ordering: .relaxed)
        sampleRateBits.store(format.mSampleRate.bitPattern, ordering: .releasing)
    }

    /// Audio thread: while analysis is on, mixes the buffers' channels to mono and appends them to the ring. Reads only.
    func capture(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard frames > 0, isAnalyzing.load(ordering: .relaxed), isFloat.load(ordering: .relaxed) else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        var channels = 0
        for buffer in buffers { channels += Int(buffer.mNumberChannels) }
        guard channels > 0 else { return }
        let gain = 1 / Float(channels)
        var done = 0
        while done < frames {
            let count = min(frames - done, Self.scratchFrames)
            scratch.update(repeating: 0, count: count)
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self), buffer.mNumberChannels > 0 else { continue }
                let stride = Int(buffer.mNumberChannels)
                let available = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * stride) - done
                for frame in 0..<min(count, max(0, available)) {
                    for channel in 0..<stride { scratch[frame] += data[(done + frame) * stride + channel] }
                }
            }
            for frame in 0..<count { scratch[frame] *= gain }
            ring.write(scratch, count: count)
            done += count
        }
    }
}

// The C callbacks. They're plain functions, outside any actor, so no isolation check runs on the audio thread.

private func tapInit(_ tap: MTAudioProcessingTap, _ clientInfo: UnsafeMutableRawPointer?, _ storageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>) {
    storageOut.pointee = clientInfo
}

private func tapFinalize(_ tap: MTAudioProcessingTap) {
    Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private func tapPrepare(_ tap: MTAudioProcessingTap, _ maxFrames: CMItemCount, _ format: UnsafePointer<AudioStreamBasicDescription>) {
    Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap))._withUnsafeGuaranteedRef { $0.prepare(format.pointee) }
}

private func tapUnprepare(_ tap: MTAudioProcessingTap) {}

private func tapProcess(
    _ tap: MTAudioProcessingTap, _ frames: CMItemCount, _ flags: MTAudioProcessingTapFlags,
    _ list: UnsafeMutablePointer<AudioBufferList>, _ framesOut: UnsafeMutablePointer<CMItemCount>, _ flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>
) {
    // The source audio lands in the output buffer list as it is; nothing below writes to it.
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flagsOut, nil, framesOut) == noErr else { return }
    Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap))._withUnsafeGuaranteedRef { $0.capture(list, frames: framesOut.pointee) }
}
