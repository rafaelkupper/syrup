import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import Syrup

@Suite(.serialized)
struct AssetAudioReaderTests {
    @Test(arguments: [false, true])
    func decodesStereo44100WAVToCanonical16kHzMonoPreservingBothChannelsAndNonAliasing(
        forceConverterFallback: Bool
    ) async throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupAssetWAV")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 0.75 s at 44.1 kHz stereo: 440 Hz on left channel, 880 Hz on right channel.
        let wavURL = dir.appending(path: "stereo.wav")
        try MediaFixtures.writeWAV(
            to: wavURL,
            sampleRate: 44_100,
            channels: 2,
            frameCount: 33_075,
            leftFrequencyHz: 440,
            rightFrequencyHz: 880,
            leftAmplitude: 0.5,
            rightAmplitude: 0.5
        )
        let originalBytes = try Data(contentsOf: wavURL)
        let originalSiblings = try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))

        let reader = AssetAudioReader(
            url: wavURL,
            limits: MediaFileLimits(chunkFrameCount: 4_096),
            forceConverterFallback: forceConverterFallback
        )
        _ = try await reader.prepare()

        var buffers: [AVAudioPCMBuffer] = []
        var samples: [Float] = []
        while let chunk = try await reader.next() {
            #expect(chunk.format.sampleRate == 16_000)
            #expect(chunk.format.channelCount == 1)
            #expect(chunk.format.commonFormat == .pcmFormatFloat32)
            #expect(chunk.format.isInterleaved == false)
            #expect(chunk.frameLength > 0)
            #expect(chunk.frameLength <= 4_096)

            let channel = try #require(chunk.floatChannelData?[0])
            let count = Int(chunk.frameLength)
            for idx in 0..<count {
                #expect(channel[idx].isFinite)
                samples.append(channel[idx])
            }
            buffers.append(chunk)
        }

        let outcome = await reader.outcome()
        await reader.close()

        // Complete frame count (~12,000 frames for 0.75s @ 16 kHz, within resampling filter tolerance).
        #expect(outcome == .completed(frameCount: Int64(samples.count)))
        #expect(abs(samples.count - 12_000) <= 512)
        #expect(buffers.count >= 3)

        // Verify yielded buffers are distinct owned allocations (no buffer reuse/aliasing).
        let addresses = Set(buffers.map { ObjectIdentifier($0) })
        #expect(addresses.count == buffers.count)

        // Both left (440 Hz) and right (880 Hz) channel tones survived downmix cleanly.
        let energy440 = MediaFixtures.toneEnergy(in: samples, frequencyHz: 440)
        let energy880 = MediaFixtures.toneEnergy(in: samples, frequencyHz: 880)
        let energy1300 = MediaFixtures.toneEnergy(in: samples, frequencyHz: 1_300)
        #expect(energy440 > 0.01)
        #expect(energy880 > 0.01)
        #expect(energy440 > energy1300 * 50)
        #expect(energy880 > energy1300 * 50)

        // Input bytes unchanged and no temporary media files written alongside.
        #expect(try Data(contentsOf: wavURL) == originalBytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) == originalSiblings)
    }

    @Test(arguments: [false, true])
    func decodesFloat32CAFAndCompressedM4AFixtures(forceConverterFallback: Bool) async throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupAssetCAFM4A")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cafURL = dir.appending(path: "tone.caf")
        try MediaFixtures.writeFloat32CAF(
            to: cafURL,
            sampleRate: 24_000,
            channels: 1,
            frameCount: 12_000, // 0.5 s -> ~8,000 frames @ 16 kHz
            frequencyHz: 660,
            amplitude: 0.5
        )
        let cafSamples = try await decodeAll(url: cafURL, forceConverterFallback: forceConverterFallback)
        #expect(abs(cafSamples.count - 8_000) <= 512)
        #expect(MediaFixtures.toneEnergy(in: cafSamples, frequencyHz: 660) > 0.02)

        let m4aURL = dir.appending(path: "tone.m4a")
        try await MediaFixtures.writeCompressedM4A(
            to: m4aURL,
            spec: .init(sampleRate: 44_100, durationSeconds: 0.6, frequencyHz: 520, amplitude: 0.5)
        )
        let m4aSamples = try await decodeAll(url: m4aURL, forceConverterFallback: forceConverterFallback)
        #expect(abs(m4aSamples.count - 9_600) <= 2_048)
        #expect(MediaFixtures.toneEnergy(in: m4aSamples, frequencyHz: 520) > 0.01)
    }

    @Test(arguments: [(AVFileType.mp4, "mp4"), (AVFileType.mov, "mov")])
    func multiTrackMovieSelectsFirstAudioTrackOnlyAndVideoOnlyRejectsNoAudioTrack(
        fileType: AVFileType,
        ext: String
    ) async throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupAssetMovie-\(ext)")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Two audio tracks: Track 1 = 440 Hz, Track 2 = 1760 Hz. Only Track 1 must be decoded.
        let multiTrackURL = dir.appending(path: "two-tracks.\(ext)")
        try await MediaFixtures.writeMovie(
            to: multiTrackURL,
            fileType: fileType,
            audioTracks: [
                .init(sampleRate: 44_100, durationSeconds: 0.5, frequencyHz: 440, amplitude: 0.5),
                .init(sampleRate: 44_100, durationSeconds: 0.5, frequencyHz: 1_760, amplitude: 0.5),
            ],
            includeVideo: true
        )
        let decoded = try await decodeAll(url: multiTrackURL, forceConverterFallback: false)
        #expect(decoded.count > 4_000)
        let firstTrackEnergy = MediaFixtures.toneEnergy(in: decoded, frequencyHz: 440)
        let secondTrackEnergy = MediaFixtures.toneEnergy(in: decoded, frequencyHz: 1_760)
        #expect(firstTrackEnergy > 0.01)
        #expect(firstTrackEnergy > secondTrackEnergy * 25)

        // Video-only container has no audio track.
        let videoOnlyURL = dir.appending(path: "video-only.\(ext)")
        try await MediaFixtures.writeMovie(
            to: videoOnlyURL,
            fileType: fileType,
            audioTracks: [],
            includeVideo: true
        )
        let videoOnlyReader = AssetAudioReader(url: videoOnlyURL)
        await #expect(throws: MediaFileError.noAudioTrack) {
            _ = try await videoOnlyReader.prepare()
        }
        #expect(await videoOnlyReader.outcome() == .failed(.noAudioTrack))
        await videoOnlyReader.close()
    }

    @Test func securityScopedAccessIsBalancedOnceAndMidReadFileReplacementIsRejected() async throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupAssetScope")
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appending(path: "sample.wav")
        try MediaFixtures.writeWAV(to: wavURL, sampleRate: 16_000, channels: 1, frameCount: 8_192)

        let starts = Mutex(0)
        let stops = Mutex(0)
        let hooks = MediaFileAccessHooks(
            startSecurityScopedAccess: { _ in
                starts.withLock { $0 += 1 }
                return true
            },
            stopSecurityScopedAccess: { _ in
                stops.withLock { $0 += 1 }
            },
            probeIdentity: { url throws(MediaFileError) in
                try MediaFileIdentity.probe(url: url)
            }
        )

        let reader = AssetAudioReader(url: wavURL, accessHooks: hooks)
        let identity = try await reader.prepare()
        let firstChunk = try await reader.next()
        #expect(firstChunk != nil)
        await reader.close()
        await reader.close() // idempotent!
        #expect(starts.withLock { $0 } == 1)
        #expect(stops.withLock { $0 } == 1)

        // Expected-identity mismatch fails before reading on a replay attempt.
        let alteredIdentity = MediaFileIdentity(
            deviceID: identity.deviceID,
            inode: identity.inode,
            fileSize: identity.fileSize + 1,
            modificationSeconds: identity.modificationSeconds,
            modificationNanoseconds: identity.modificationNanoseconds
        )
        let replayReader = AssetAudioReader(url: wavURL)
        await #expect(throws: MediaFileError.unreadableFile) {
            _ = try await replayReader.prepare(expectedIdentity: alteredIdentity)
        }
        await replayReader.close()

        // Mid-read replacement is caught at EOF before reporting completion.
        let probeCalls = Mutex(0)
        let mutatingHooks = MediaFileAccessHooks(
            startSecurityScopedAccess: { _ in false },
            stopSecurityScopedAccess: { _ in },
            probeIdentity: { url throws(MediaFileError) in
                let real = try MediaFileIdentity.probe(url: url)
                let count = probeCalls.withLock { count in
                    count += 1
                    return count
                }
                // First two probes happen in prepare() (initial + post-metadata); 3rd probe is at EOF.
                if count >= 3 {
                    return MediaFileIdentity(
                        deviceID: real.deviceID,
                        inode: real.inode,
                        fileSize: real.fileSize + 42,
                        modificationSeconds: real.modificationSeconds,
                        modificationNanoseconds: real.modificationNanoseconds
                    )
                }
                return real
            }
        )
        let changedReader = AssetAudioReader(url: wavURL, accessHooks: mutatingHooks)
        _ = try await changedReader.prepare()
        await #expect(throws: MediaFileError.unreadableFile) {
            while try await changedReader.next() != nil {}
        }
        #expect(await changedReader.outcome() == .failed(.unreadableFile))
        await changedReader.close()
    }

    @Test func cancellationMidReadLatchesCancelledAndStopsFurtherPulls() async throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupAssetCancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appending(path: "long.wav")
        try MediaFixtures.writeWAV(to: wavURL, sampleRate: 16_000, channels: 1, frameCount: 32_000)

        let reader = AssetAudioReader(url: wavURL, limits: MediaFileLimits(chunkFrameCount: 2_048))
        _ = try await reader.prepare()
        let first = try await reader.next()
        #expect(first?.frameLength == 2_048)

        await reader.cancel()
        await reader.cancel() // idempotent
        #expect(await reader.outcome() == .cancelled)

        await #expect(throws: CancellationError.self) {
            _ = try await reader.next()
        }
        await reader.close()
    }

    @Test func oversizedBlockLimitRejectsMalformedBlocks() async throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupAssetBlockCap")
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appending(path: "sample.wav")
        try MediaFixtures.writeWAV(to: wavURL, sampleRate: 16_000, channels: 1, frameCount: 8_192)

        // Inject a tiny maximumBlockByteCount (16 bytes) so AVAssetReader's sample block exceeds it.
        let reader = AssetAudioReader(
            url: wavURL,
            limits: MediaFileLimits(maximumBlockByteCount: 16)
        )
        _ = try await reader.prepare()
        await #expect(throws: MediaFileError.decodeFailed) {
            _ = try await reader.next()
        }
        #expect(await reader.outcome() == .failed(.decodeFailed))
        await reader.close()
    }

    @Test func converterFallbackSurfacesConvertAndFinishFailuresAsDecodeFailed() async throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupAssetConverterFailure")
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appending(path: "sample.wav")
        try MediaFixtures.writeWAV(to: wavURL, sampleRate: 16_000, channels: 1, frameCount: 4_096)

        let failingConvertReader = AssetAudioReader(
            url: wavURL,
            forceConverterFallback: true,
            makeFallbackConverter: { FailingPCMConverter(failOnConvert: true, failOnFinish: false) }
        )
        _ = try await failingConvertReader.prepare()
        await #expect(throws: MediaFileError.decodeFailed) {
            _ = try await failingConvertReader.next()
        }
        #expect(await failingConvertReader.outcome() == .failed(.decodeFailed))
        await failingConvertReader.close()

        let failingFinishReader = AssetAudioReader(
            url: wavURL,
            forceConverterFallback: true,
            makeFallbackConverter: { FailingPCMConverter(failOnConvert: false, failOnFinish: true) }
        )
        _ = try await failingFinishReader.prepare()
        await #expect(throws: MediaFileError.decodeFailed) {
            while try await failingFinishReader.next() != nil {}
        }
        #expect(await failingFinishReader.outcome() == .failed(.decodeFailed))
        await failingFinishReader.close()
    }

    private func decodeAll(url: URL, forceConverterFallback: Bool) async throws -> [Float] {
        let reader = AssetAudioReader(url: url, forceConverterFallback: forceConverterFallback)
        _ = try await reader.prepare()
        var samples: [Float] = []
        while let chunk = try await reader.next() {
            let channel = try #require(chunk.floatChannelData?[0])
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(chunk.frameLength)))
        }
        let outcome = await reader.outcome()
        await reader.close()
        #expect(outcome == .completed(frameCount: Int64(samples.count)))
        return samples
    }
}

private struct FailingPCMConverter: PCMBufferConverting {
    let failOnConvert: Bool
    let failOnFinish: Bool

    mutating func convert(_ buffer: AVAudioPCMBuffer) throws -> [AVAudioPCMBuffer] {
        if failOnConvert {
            throw MediaFileError.decodeFailed
        }
        return [buffer]
    }

    mutating func finish() throws -> [AVAudioPCMBuffer] {
        if failOnFinish {
            throw MediaFileError.decodeFailed
        }
        return []
    }
}
