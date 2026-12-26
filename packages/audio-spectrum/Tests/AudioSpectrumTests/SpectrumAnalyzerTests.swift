import AVFAudio
import Foundation
import Testing
@testable import AudioSpectrum

private let rate = 44_100.0
private let layout = SpectrumLayout.standard

private func sine(_ frequency: Double, amplitude: Float = 0.5, count: Int = layout.frameCount) -> [Float] {
    (0..<count).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
}

/// Seeded noise, so every run analyzes the same frames.
private func noise(seed: UInt64, count: Int) -> [Float] {
    var state = seed
    return (0..<count).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(Int64(bitPattern: state) >> 40) / Float(1 << 23) * 0.5
    }
}

@Suite struct SpectrumAnalyzerTests {
    /// Hand-worked bands: the edges are 40 Hz x 400^(i/24), so band 3 is 84.6-108.6 Hz, band 12 is 800-1,026.9 Hz and
    /// band 21 is 7,566-9,712 Hz.
    @Test(arguments: zip([100.0, 1_000.0, 8_000.0], [3, 12, 21]))
    func sineLandsInItsBand(_ frequency: Double, _ expected: Int) throws {
        let analyzer = SpectrumAnalyzer(sampleRate: rate)
        let decibels = analyzer.decibels(of: sine(frequency))
        #expect(decibels.count == 24)
        #expect(layout.band(containing: frequency) == expected)
        let peak = try #require(decibels.indices.max { decibels[$0] < decibels[$1] })
        #expect(peak == expected, "\(frequency) Hz peaked in band \(peak), not \(expected): \(decibels)")
        // The tone itself reads near its level: 0.5 is -6 dB.
        #expect(abs(decibels[expected] - -6.02) < 1.5, "\(decibels[expected]) dB")
        for band in [expected - 2, expected + 2] where decibels.indices.contains(band) {
            #expect(decibels[expected] - decibels[band] >= 30, "Band \(band) is only \(decibels[expected] - decibels[band]) dB under the \(frequency) Hz tone")
        }
    }

    @Test func silenceIsAtTheFloor() {
        let analyzer = SpectrumAnalyzer(sampleRate: rate)
        let silence = [Float](repeating: 0, count: layout.frameCount)
        #expect(analyzer.decibels(of: silence) == [Float](repeating: -80, count: 24))
        #expect(analyzer.update(with: silence) == [Float](repeating: 0, count: 24))
        // Fewer frames than a window, and none at all, read as silence too.
        #expect(analyzer.update(with: []).allSatisfy { $0 == 0 })
    }

    @Test func smoothingRisesFastAndFallsSlow() throws {
        let analyzer = SpectrumAnalyzer(sampleRate: rate)
        let tone = sine(1_000)
        let band = 12  // 800-1,026.9 Hz
        let target = layout.level(analyzer.decibels(of: tone)[band])
        // A 0.5 sine reads about -6 dB, which maps to (80 - 6) / 80 on the 0...1 scale.
        #expect(abs(target - 0.925) < 0.02, "\(target)")
        // Up: 0.6 of the way in one update.
        let first = analyzer.update(with: tone)[band]
        #expect(abs(first - 0.6 * target) < 1e-6)
        let second = analyzer.update(with: tone)[band]
        #expect(abs(second - (first + 0.6 * (target - first))) < 1e-6)
        // Down: only 0.12 of the way per update, whether silence arrives or no audio does.
        let silence = [Float](repeating: 0, count: layout.frameCount)
        let fell = analyzer.update(with: silence)[band]
        #expect(abs(fell - 0.88 * second) < 1e-6)
        let decayed = analyzer.decay()[band]
        #expect(abs(decayed - 0.88 * fell) < 1e-6)
        // Rising takes one update to pass half the target; falling below half from the top takes more than five.
        var bars = Float(1)
        var steps = 0
        while bars > 0.5 { bars = layout.smoothed(bars, toward: 0); steps += 1 }
        #expect(steps > 5)
        #expect(layout.smoothed(0, toward: 1) > 0.5)
    }

    @Test func sameInputSameBands() {
        let frames = zip(noise(seed: 94, count: 5_000), sine(440, count: 5_000)).map { $0 + $1 }
        let one = SpectrumAnalyzer(sampleRate: rate), two = SpectrumAnalyzer(sampleRate: rate)
        for _ in 0..<3 {
            let a = one.update(with: frames), b = two.update(with: frames)
            #expect(a.map(\.bitPattern) == b.map(\.bitPattern))
        }
        #expect(one.decibels(of: frames).map(\.bitPattern) == two.decibels(of: frames).map(\.bitPattern))
        // Only the last 2,048 frames count.
        #expect(one.decibels(of: Array(frames.suffix(layout.frameCount))).map(\.bitPattern) == one.decibels(of: frames).map(\.bitPattern))
    }

    @Test func bandEdgesAreLogSpacedFrom40HzTo16kHz() {
        #expect(layout.edges.count == 25)
        #expect(layout.edges.first == 40)
        #expect(abs(layout.edges[12] - 800) < 1e-9, "the middle edge is the geometric mean of 40 Hz and 16 kHz")
        #expect(abs(layout.edges[24] - 16_000) < 1e-9)
        #expect(layout.band(containing: 39.9) == nil)
        #expect(layout.band(containing: 40) == 0)
        #expect(layout.band(containing: 15_999) == 23)
        #expect(layout.band(containing: 16_000) == nil)
    }

    /// A 1,024-frame layout without padding, the other shape apps use.
    @Test func aSmallerLayoutStillFindsTheTone() throws {
        let small = SpectrumLayout(frameCount: 1_024, padding: 1, floorDecibels: -60, fall: 0.18)
        let analyzer = SpectrumAnalyzer(sampleRate: rate, layout: small)
        let decibels = analyzer.decibels(of: sine(1_000))
        #expect(decibels.indices.max { decibels[$0] < decibels[$1] } == small.band(containing: 1_000))
        #expect(analyzer.magnitudes.count == 512)
        #expect(abs((analyzer.magnitudes.max() ?? 0) - 0.5) < 0.08)
        analyzer.reset()
        #expect(analyzer.magnitudes.allSatisfy { $0 == 0 })
    }

    /// At 16 kHz nothing above 8 kHz exists, so those bands stay empty instead of repeating the top bin.
    @Test func bandsAboveTheSampleRateStayEmpty() {
        let analyzer = SpectrumAnalyzer(sampleRate: 16_000)
        let loud = (0..<2_048).map { $0.isMultiple(of: 2) ? Float(1) : -1 }
        let decibels = analyzer.decibels(of: loud)
        for band in 0..<24 where layout.edges[band] >= 8_000 { #expect(decibels[band] == -80, "band \(band)") }
    }

    @Test(arguments: [true, false]) func monoFramesAveragesTheNewestFrames(interleaved: Bool) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: interleaved))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let channels = try #require(buffer.floatChannelData)
        for (frame, pair) in [(1, 0), (0, 1), (-1, -1), (0.5, 0)].enumerated() {
            channels[0][frame * buffer.stride] = Float(pair.0)
            channels[1][frame * buffer.stride] = Float(pair.1)
        }
        #expect(buffer.monoFrames(newest: 3) == [0.5, -1, 0.25])
        #expect(buffer.monoFrames(newest: 100) == [0.5, 0.5, -1, 0.25])
        #expect(buffer.monoFrames(newest: 0).isEmpty)
    }
}
