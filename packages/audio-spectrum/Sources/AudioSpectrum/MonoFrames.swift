import AVFAudio

public extension AVAudioPCMBuffer {
    /// The newest `limit` frames with every channel averaged into one, ready for `SpectrumAnalyzer.update(with:)`. Empty
    /// when the buffer holds no 32-bit float audio.
    func monoFrames(newest limit: Int) -> [Float] {
        guard let channels = floatChannelData, format.channelCount > 0 else { return [] }
        let count = min(Int(frameLength), max(0, limit))
        let start = Int(frameLength) - count
        let gain = 1 / Float(format.channelCount)
        var mono = [Float](repeating: 0, count: count)
        for channel in 0..<Int(format.channelCount) {
            // `stride` is the channel count when the buffer is interleaved, and `channels[n]` already starts at channel n.
            for frame in 0..<count { mono[frame] += channels[channel][(start + frame) * stride] * gain }
        }
        return mono
    }
}
