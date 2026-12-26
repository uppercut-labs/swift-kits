import Accelerate

/// Turns the newest frames of a sound into bar heights. The same frames always give the same bars.
///
/// The frames get a Hann window and a real FFT. Each band takes the loudest bin inside it, in decibels, and its bar moves
/// toward that level at the layout's `rise` or `fall`.
///
/// One thread at a time: use it from the main thread, or guard it. It allocates, so keep it off the audio thread.
public final class SpectrumAnalyzer {
    public let layout: SpectrumLayout
    public let sampleRate: Double
    /// The bar heights, 0...1, lowest band first, after the last `update(with:)` or `decay()`.
    public private(set) var bands: [Float]
    /// The last analyzed spectrum, one linear magnitude per FFT bin; a full-scale sine reads 1.
    public private(set) var magnitudes: [Float]

    private let fft: vDSP.FFT<DSPSplitComplex>
    private let window: [Float]
    /// Scales a bin so a full-scale sine reads 1: the real FFT's factor of two over the window's sum.
    private let scale: Float
    private let bins: [ClosedRange<Int>?]
    private var padded: [Float]
    private var real: [Float]
    private var imaginary: [Float]

    public init(sampleRate: Double, layout: SpectrumLayout = .standard) {
        precondition(sampleRate > 0, "sampleRate must be positive")
        self.layout = layout
        self.sampleRate = sampleRate
        let count = layout.frameCount * layout.padding
        guard let fft = vDSP.FFT(log2n: vDSP_Length(count.trailingZeroBitCount), radix: .radix2, ofType: DSPSplitComplex.self) else {
            fatalError("vDSP couldn't set up a \(count)-point FFT")
        }
        self.fft = fft
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: layout.frameCount, isHalfWindow: false)
        scale = 1 / vDSP.sum(window)
        bins = layout.bins(sampleRate: sampleRate)
        bands = [Float](repeating: 0, count: layout.bandCount)
        magnitudes = [Float](repeating: 0, count: count / 2)
        padded = [Float](repeating: 0, count: count)
        real = [Float](repeating: 0, count: count / 2)
        imaginary = [Float](repeating: 0, count: count / 2)
    }

    /// Each band's level in decibels, never below the floor, for the last `frameCount` of `frames`. Fewer frames count as
    /// silence followed by them.
    public func decibels(of frames: [Float]) -> [Float] {
        transform(frames)
        return bins.map { range in
            guard let range else { return layout.floorDecibels }
            var peak: Float = 0
            for bin in range { peak = max(peak, magnitudes[bin]) }
            return max(layout.floorDecibels, 20 * log10(max(peak, .leastNormalMagnitude)))
        }
    }

    /// Analyzes `frames` and moves the bars toward them.
    @discardableResult
    public func update(with frames: [Float]) -> [Float] {
        let targets = decibels(of: frames)
        for band in bands.indices { bands[band] = layout.smoothed(bands[band], toward: layout.level(targets[band])) }
        return bands
    }

    /// Moves the bars toward silence, for display frames that bring no new audio.
    @discardableResult
    public func decay() -> [Float] {
        for band in bands.indices { bands[band] = layout.smoothed(bands[band], toward: 0) }
        return bands
    }

    /// Drops the bars and the spectrum to silence at once.
    public func reset() {
        bands = [Float](repeating: 0, count: layout.bandCount)
        magnitudes = [Float](repeating: 0, count: magnitudes.count)
    }

    private func transform(_ frames: [Float]) {
        let count = padded.count
        let used = min(frames.count, layout.frameCount)
        let offset = layout.frameCount - used
        vDSP.clear(&padded)
        frames.withUnsafeBufferPointer { source in
            guard let source = source.baseAddress else { return }
            window.withUnsafeBufferPointer { window in
                padded.withUnsafeMutableBufferPointer { padded in
                    vDSP_vmul(source + (frames.count - used), 1, window.baseAddress! + offset, 1, padded.baseAddress! + offset, 1, vDSP_Length(used))
                }
            }
        }
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                padded.withUnsafeBytes { bytes in
                    vDSP_ctoz(bytes.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(count / 2))
                }
                fft.forward(input: split, output: &split)
                vDSP.absolute(split, result: &magnitudes)
            }
        }
        vDSP.multiply(scale, magnitudes, result: &magnitudes)
    }
}
