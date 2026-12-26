import AVFoundation
import Foundation
import Testing
@testable import AudioSpectrum

private let rate = 44_100.0
private let seconds = 20

/// A seeded stereo signal: two tones per channel under a little noise, different on each side.
private func signal(frames: Int) -> (left: [Float], right: [Float]) {
    var state: UInt64 = 0x5EED
    func noise() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(Int64(bitPattern: state) >> 40) / Float(1 << 23) * 0.05
    }
    var left = [Float](repeating: 0, count: frames), right = left
    for frame in 0..<frames {
        let time = Double(frame) / rate
        left[frame] = Float(0.3 * sin(2 * .pi * 220 * time) + 0.2 * sin(2 * .pi * 3_300 * time)) + noise()
        right[frame] = Float(0.25 * sin(2 * .pi * 97 * time) + 0.2 * sin(2 * .pi * 9_100 * time)) + noise()
    }
    return (left, right)
}

private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "PlayerAudioTapTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// LPCM `.caf`, 32-bit float.
private func writeCAF(to url: URL, seconds: Int) throws {
    let frames = AVAudioFrameCount(Double(seconds) * rate)
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    let (left, right) = signal(frames: Int(frames))
    let channels = try #require(buffer.floatChannelData)
    left.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress!, count: left.count) }
    right.withUnsafeBufferPointer { channels[1].update(from: $0.baseAddress!, count: right.count) }
    buffer.frameLength = frames
    let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: buffer)
    file.close()
}

/// AAC `.m4a` through `AVAssetWriter`, fed interleaved float buffers of 4,096 frames.
private func writeM4A(to url: URL, seconds: Int) async throws {
    let frames = Int(Double(seconds) * rate)
    let (left, right) = signal(frames: frames)
    var interleaved = [Float](repeating: 0, count: frames * 2)
    for frame in 0..<frames { interleaved[frame * 2] = left[frame]; interleaved[frame * 2 + 1] = right[frame] }

    var description = AudioStreamBasicDescription(
        mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    var format: CMAudioFormatDescription?
    try #require(CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                                magicCookie: nil, extensions: nil, formatDescriptionOut: &format) == noErr)
    let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
    ])
    input.expectsMediaDataInRealTime = false
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    var start = 0
    while start < frames {
        let count = min(4_096, frames - start)
        let bytes = count * 8
        var block: CMBlockBuffer?
        try #require(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                        customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                                        flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr)
        let data = try #require(block)
        try interleaved.withUnsafeBytes { raw in
            try #require(CMBlockBufferReplaceDataBytes(with: raw.baseAddress! + start * 8, blockBuffer: data, offsetIntoDestination: 0, dataLength: bytes) == noErr)
        }
        var sample: CMSampleBuffer?
        try #require(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: data, formatDescription: try #require(format), sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(rate)), packetDescriptions: nil,
            sampleBufferOut: &sample) == noErr)
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        try #require(input.append(try #require(sample)))
        start += count
    }
    input.markAsFinished()
    await writer.finishWriting()
    try #require(writer.status == .completed, "\(String(describing: writer.error))")
}

/// Reads every sample through `AVAssetReaderAudioMixOutput` as interleaved 32-bit float, optionally with `mix`.
/// `progress` hears how many frames have come out so far.
private func readAll(_ url: URL, mix: (AVAssetTrack) -> AVAudioMix? = { _ in nil }, progress: (Int) -> Void = { _ in }) async throws -> [Float] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
    ])
    output.audioMix = mix(track)
    reader.add(output)
    try #require(reader.startReading(), "\(String(describing: reader.error))")
    var samples: [Float] = []
    while let buffer = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
        let length = CMBlockBufferGetDataLength(block)
        var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
        try chunk.withUnsafeMutableBytes { raw in
            try #require(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!) == noErr)
        }
        samples.append(contentsOf: chunk)
        progress(samples.count / 2)
    }
    try #require(reader.status == .completed, "\(String(describing: reader.error))")
    return samples
}

/// Decode compressed audio once so both reader paths receive identical PCM, independent of AAC decoder rounding.
private func writeDecodedCAF(_ samples: [Float], to url: URL) throws {
    let frames = samples.count / 2
    let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: true))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
    buffer.frameLength = AVAudioFrameCount(frames)
    let data = try #require(buffer.floatChannelData)[0]
    samples.withUnsafeBufferPointer { data.update(from: $0.baseAddress!, count: samples.count) }

    // The production analysis receives this exact decoded buffer, not a second AAC decode.
    let state = TapState(ringCapacity: frames)
    state.prepare(format.streamDescription.pointee)
    state.isAnalyzing.store(true, ordering: .relaxed)
    state.capture(buffer.mutableAudioBufferList, frames: frames)
    #expect(state.ring.totalWritten == frames)
    #expect(samples.indices.allSatisfy { samples[$0].bitPattern == data[$0].bitPattern }, "Analysis changed decoded source samples")

    let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: true)
    try file.write(from: buffer)
    file.close()
}

@Suite struct PlayerAudioTapTests {
    @Test(arguments: ["caf", "m4a"])
    func passThroughIsBitIdentical(_ kind: String) async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "seeded.\(kind)")
        if kind == "caf" { try writeCAF(to: url, seconds: seconds) } else { try await writeM4A(to: url, seconds: seconds) }

        let plain = try await readAll(url)
        #expect(plain.count >= Int(Double(seconds) * rate) * 2, "Only \(plain.count / 2) frames came out")

        // Independent AAC decodes can differ by a float ULP even with no tap. Freeze the decoded
        // input losslessly; the callback must still preserve every bit while analysis switches off.
        let tapInput: URL
        if kind == "m4a" {
            tapInput = folder.appending(path: "decoded.caf")
            try writeDecodedCAF(plain, to: tapInput)
            let frozen = try await readAll(tapInput)
            #expect(frozen.map(\.bitPattern) == plain.map(\.bitPattern), "The frozen input changed decoded samples")
        } else { tapInput = url }
        let tap = try PlayerAudioTap()
        tap.isAnalyzing = true
        var capturedAtSwitch: Int?
        let half = plain.count / 4
        let tapped = try await readAll(tapInput, mix: { tap.audioMix(for: $0) }, progress: { frames in
            if capturedAtSwitch == nil, frames >= half {
                tap.isAnalyzing = false
                capturedAtSwitch = tap.framesCaptured
            }
        })
        let switched = try #require(capturedAtSwitch)
        #expect(switched > 0, "The tap never ran in the reader, so the comparison would prove nothing")
        #expect(tap.framesCaptured - switched < Int(rate), "The tap kept copying after analysis went off")
        #expect(tap.sampleRate == rate)

        #expect(tapped.count == plain.count)
        let different = plain.indices.first { $0 >= tapped.count || plain[$0].bitPattern != tapped[$0].bitPattern }
        #expect(different == nil, "Sample \(different ?? -1) differs: \(different.map { "\(plain[$0]) vs \(tapped[$0])" } ?? "")")
    }

    @Test func compressedAudioReachesTheRealTap() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "encoded.m4a")
        try await writeM4A(to: url, seconds: 2)
        let tap = try PlayerAudioTap()
        tap.isAnalyzing = true
        let samples = try await readAll(url, mix: { tap.audioMix(for: $0) })
        #expect(samples.count >= Int(2 * rate) * 2)
        #expect(samples.contains { $0 != 0 })
        #expect(tap.framesCaptured > 0)
        #expect(tap.sampleRate == rate)
    }

    @Test func theSystemCanCreateATap() {
        #expect(PlayerAudioTap.isAvailable())
    }
}
