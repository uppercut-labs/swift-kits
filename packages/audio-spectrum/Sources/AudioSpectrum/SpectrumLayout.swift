import Foundation

/// How a `SpectrumAnalyzer` cuts sound into bars: the window it reads, the bands it reports and how the bars move.
public struct SpectrumLayout: Hashable, Sendable {
    /// Frames of audio per analysis, a power of two. More frames separate low notes better and react more slowly.
    public let frameCount: Int
    /// How many times longer than the window the FFT is, a power of two. Padding adds no resolution, but it samples the
    /// spectrum finely enough to read a bass band narrower than one bin at its own center instead of its neighbor's.
    public let padding: Int
    public let bandCount: Int
    /// The outer edges of the bands in hertz. The bands between them are log-spaced.
    public let range: ClosedRange<Double>
    /// The level that reads as an empty bar. 0 dB, a full-scale sine, reads as a full one.
    public let floorDecibels: Float
    /// How far a bar moves toward a louder level per update, 0...1.
    public let rise: Float
    /// How far a bar moves toward a quieter level per update, 0...1.
    public let fall: Float

    /// 24 bands from 40 Hz to 16 kHz over 2,048 frames, with a -80 dB floor.
    public static let standard = SpectrumLayout()

    public init(
        frameCount: Int = 2_048, padding: Int = 4, bandCount: Int = 24, range: ClosedRange<Double> = 40...16_000,
        floorDecibels: Float = -80, rise: Float = 0.6, fall: Float = 0.12
    ) {
        precondition(frameCount >= 4 && frameCount.nonzeroBitCount == 1, "frameCount must be a power of two, at least 4")
        precondition(padding >= 1 && padding.nonzeroBitCount == 1, "padding must be a power of two")
        precondition(bandCount > 0, "bandCount must be positive")
        precondition(range.lowerBound > 0 && range.lowerBound < range.upperBound, "range must be above 0 Hz and not empty")
        precondition(floorDecibels < 0, "floorDecibels must be below 0")
        self.frameCount = frameCount
        self.padding = padding
        self.bandCount = bandCount
        self.range = range
        self.floorDecibels = floorDecibels
        self.rise = rise
        self.fall = fall
    }

    /// The `bandCount + 1` band edges in hertz, lowest first.
    public var edges: [Double] {
        let ratio = range.upperBound / range.lowerBound
        return (0...bandCount).map { range.lowerBound * pow(ratio, Double($0) / Double(bandCount)) }
    }

    /// The band a frequency falls in, or nil outside `range`.
    public func band(containing frequency: Double) -> Int? {
        guard frequency >= range.lowerBound, frequency < range.upperBound else { return nil }
        let position = log(frequency / range.lowerBound) / log(range.upperBound / range.lowerBound)
        return min(bandCount - 1, Int(position * Double(bandCount)))
    }

    /// Maps decibels to a bar height: the floor and below is 0, 0 dB and above is 1.
    public func level(_ decibels: Float) -> Float {
        min(1, max(0, (decibels - floorDecibels) / -floorDecibels))
    }

    /// One smoothing step from `current` toward `target`.
    public func smoothed(_ current: Float, toward target: Float) -> Float {
        current + (target > current ? rise : fall) * (target - current)
    }

    /// The FFT bins each band reads at `sampleRate`, or nil for a band above what that rate can carry. A band at least two
    /// unpadded bins wide reads every bin inside it; a narrower one reads the bin nearest its center (its geometric mean).
    func bins(sampleRate: Double) -> [ClosedRange<Int>?] {
        let count = frameCount * padding
        let width = sampleRate / Double(count)
        let resolution = sampleRate / Double(frameCount)
        let last = count / 2 - 1
        let edges = edges
        return (0..<bandCount).map { band in
            let low = edges[band], high = edges[band + 1]
            guard low < sampleRate / 2 else { return nil }
            if high - low < 2 * resolution {
                let center = min(last, max(1, Int((sqrt(low * high) / width).rounded())))
                return center...center
            }
            let first = min(last, Int((low / width).rounded(.up)))
            let end = min(last, Int((high / width).rounded(.up)) - 1)
            return first...max(first, end)
        }
    }
}
