import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing

/// Test-only synthetic media fixture writers. Lives strictly under `Tests/SyrupTests/` so `Sources/`
/// never touches write-capable audio APIs.
enum MediaFixtures {
    struct AudioTrackSpec: Sendable {
        let sampleRate: Double
        let durationSeconds: Double
        let frequencyHz: Double
        let amplitude: Float

        init(
            sampleRate: Double = 44_100,
            durationSeconds: Double = 0.5,
            frequencyHz: Double = 440,
            amplitude: Float = 0.5
        ) {
            self.sampleRate = sampleRate
            self.durationSeconds = durationSeconds
            self.frequencyHz = frequencyHz
            self.amplitude = amplitude
        }
    }

    static func makeTemporaryDirectory(prefix: String = "SyrupMediaFixture") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Writes a deterministic 16-bit PCM RIFF WAV with independent left/right sine tones.
    static func writeWAV(
        to url: URL,
        sampleRate: Int = 44_100,
        channels: Int = 2,
        frameCount: Int,
        leftFrequencyHz: Double = 440,
        rightFrequencyHz: Double = 880,
        leftAmplitude: Float = 0.5,
        rightAmplitude: Float = 0.5
    ) throws {
        let bitsPerSample: UInt16 = 16
        let blockAlign = UInt16(channels * Int(bitsPerSample / 8))
        let byteRate = UInt32(sampleRate * Int(blockAlign))
        let dataSize = UInt32(frameCount * Int(blockAlign))
        let riffChunkSize = UInt32(36) + dataSize

        var data = Data()
        data.reserveCapacity(Int(44 + dataSize))
        data.append(contentsOf: "RIFF".utf8)
        appendLittleEndian(riffChunkSize, to: &data)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLittleEndian(UInt32(16), to: &data)
        appendLittleEndian(UInt16(1), to: &data) // PCM
        appendLittleEndian(UInt16(channels), to: &data)
        appendLittleEndian(UInt32(sampleRate), to: &data)
        appendLittleEndian(byteRate, to: &data)
        appendLittleEndian(blockAlign, to: &data)
        appendLittleEndian(bitsPerSample, to: &data)
        data.append(contentsOf: "data".utf8)
        appendLittleEndian(dataSize, to: &data)

        for frame in 0..<frameCount {
            let t = Double(frame) / Double(sampleRate)
            for channel in 0..<channels {
                let sample: Float
                if channel == 0 {
                    sample = leftAmplitude * Float(sin(2.0 * .pi * leftFrequencyHz * t))
                } else {
                    sample = rightAmplitude * Float(sin(2.0 * .pi * rightFrequencyHz * t))
                }
                let clamped = max(-1.0, min(1.0, sample))
                let intSample = Int16((clamped * Float(Int16.max)).rounded())
                appendLittleEndian(intSample, to: &data)
            }
        }

        try data.write(to: url, options: .atomic)
    }

    /// Writes a Float32 Core Audio Format (`.caf`) fixture using test-only `AVAudioFile`.
    static func writeFloat32CAF(
        to url: URL,
        sampleRate: Double = 24_000,
        channels: AVAudioChannelCount = 1,
        frameCount: Int = 12_000,
        frequencyHz: Double = 660,
        amplitude: Float = 0.45
    ) throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        ))
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)))
        buffer.frameLength = AVAudioFrameCount(frameCount)
        for ch in 0..<Int(channels) {
            let ptr = try #require(buffer.floatChannelData?[ch])
            for frame in 0..<frameCount {
                let t = Double(frame) / sampleRate
                ptr[frame] = amplitude * Float(sin(2.0 * .pi * frequencyHz * t))
            }
        }
        try file.write(from: buffer)
    }

    /// Writes an AAC-compressed `.m4a` fixture using test-only `AVAssetWriter`.
    static func writeCompressedM4A(
        to url: URL,
        spec: AudioTrackSpec = AudioTrackSpec(sampleRate: 44_100, durationSeconds: 0.6, frequencyHz: 520, amplitude: 0.5)
    ) async throws {
        try await writeContainer(to: url, fileType: .m4a, audioTracks: [spec], includeVideo: false)
    }

    /// Writes an `.mp4` or `.mov` container with 0, 1, or 2 AAC audio tracks and optional H.264 video.
    static func writeMovie(
        to url: URL,
        fileType: AVFileType,
        audioTracks: [AudioTrackSpec],
        includeVideo: Bool
    ) async throws {
        try await writeContainer(to: url, fileType: fileType, audioTracks: audioTracks, includeVideo: includeVideo)
    }

    /// Measures narrowband tone energy (Goertzel magnitude squared normalized by sample count)
    /// to verify which audio track or channel was decoded without external DSP libraries.
    static func toneEnergy(in samples: [Float], sampleRate: Double = 16_000, frequencyHz: Double) -> Double {
        guard samples.isEmpty == false else { return 0 }
        let omega = 2.0 * .pi * frequencyHz / sampleRate
        let coeff = 2.0 * cos(omega)
        var s0 = 0.0
        var s1 = 0.0
        var s2 = 0.0
        for sample in samples {
            s0 = Double(sample) + coeff * s1 - s2
            s2 = s1
            s1 = s0
        }
        let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
        return power / Double(samples.count * samples.count)
    }

    // MARK: - Private helpers

    private static func writeContainer(
        to url: URL,
        fileType: AVFileType,
        audioTracks: [AudioTrackSpec],
        includeVideo: Bool
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)

        var audioInputs: [(input: AVAssetWriterInput, spec: AudioTrackSpec)] = []
        for spec in audioTracks {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: spec.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            try #require(writer.canAdd(input))
            writer.add(input)
            audioInputs.append((input, spec))
        }

        var videoInput: AVAssetWriterInput?
        var pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor?
        if includeVideo {
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: 64,
                AVVideoHeightKey: 64,
            ]
            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: vInput,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: 64,
                    kCVPixelBufferHeightKey as String: 64,
                ]
            )
            try #require(writer.canAdd(vInput))
            writer.add(vInput)
            videoInput = vInput
            pixelAdaptor = adaptor
        }

        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        if let videoInput, let pixelAdaptor {
            let duration = audioTracks.first?.durationSeconds ?? 0.4
            let frameCount = max(2, Int((duration * 10).rounded()))
            for index in 0..<frameCount {
                while videoInput.isReadyForMoreMediaData == false {
                    try await Task.sleep(for: .milliseconds(2))
                }
                var pixelBuffer: CVPixelBuffer?
                let status = CVPixelBufferCreate(
                    kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixelBuffer
                )
                try #require(status == kCVReturnSuccess)
                let buffer = try #require(pixelBuffer)
                let pts = CMTime(value: CMTimeValue(index), timescale: 10)
                try #require(pixelAdaptor.append(buffer, withPresentationTime: pts))
            }
            videoInput.markAsFinished()
        }

        for (input, spec) in audioInputs {
            let totalFrames = Int((spec.sampleRate * spec.durationSeconds).rounded())
            let chunkFrames = 2_048
            var written = 0
            while written < totalFrames {
                while input.isReadyForMoreMediaData == false {
                    try await Task.sleep(for: .milliseconds(2))
                }
                let count = min(chunkFrames, totalFrames - written)
                let sampleBuffer = try makeAudioSampleBuffer(
                    sampleRate: spec.sampleRate,
                    startFrame: written,
                    frameCount: count,
                    frequencyHz: spec.frequencyHz,
                    amplitude: spec.amplitude
                )
                try #require(input.append(sampleBuffer))
                written += count
            }
            input.markAsFinished()
        }

        await writer.finishWriting()
        try #require(writer.status == .completed, "AVAssetWriter failed: \(String(describing: writer.error))")
    }

    private static func makeAudioSampleBuffer(
        sampleRate: Double,
        startFrame: Int,
        frameCount: Int,
        frequencyHz: Double,
        amplitude: Float
    ) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        let formatStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        )
        try #require(formatStatus == noErr)
        let description = try #require(formatDescription)

        let byteCount = frameCount * MemoryLayout<Float>.size
        var samples = [Float](repeating: 0, count: frameCount)
        for index in 0..<frameCount {
            let t = Double(startFrame + index) / sampleRate
            samples[index] = amplitude * Float(sin(2.0 * .pi * frequencyHz * t))
        }

        var blockBuffer: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        try #require(allocStatus == kCMBlockBufferNoErr)
        let block = try #require(blockBuffer)
        let replaceStatus = samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(
                with: raw.baseAddress!,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        try #require(replaceStatus == kCMBlockBufferNoErr)

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
            presentationTimeStamp: CMTime(value: CMTimeValue(startFrame), timescale: CMTimeScale(sampleRate)),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: description,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        try #require(createStatus == noErr)
        return try #require(sampleBuffer)
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
