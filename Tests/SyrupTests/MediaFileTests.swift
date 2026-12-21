import AVFoundation
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Syrup

@Suite(.serialized)
struct MediaFileTests {
    @Test(arguments: [
        "mp3", "MP3", "wav", "WAV", "wave", "Wave", "m4a", "M4A",
        "aac", "AAC", "flac", "FLAC", "aif", "AIF", "aiff", "AIFF",
        "aifc", "AIFC", "caf", "CAF", "mp4", "MP4", "mov", "MoV",
    ])
    func catalogAcceptsEveryAllowedExtensionCaseInsensitively(ext: String) throws {
        let url = URL(fileURLWithPath: "/tmp/sample.\(ext)")
        try MediaFileCatalog.validateLocalFileURL(url)
        #expect(MediaFileCatalog.isSupportedExtension(ext))
    }

    @Test func catalogIncludesAllElevenConcreteContentTypesIncludingAIFC() {
        let expected: Set<String> = [
            "public.mp3",
            "com.microsoft.waveform-audio",
            "com.apple.m4a-audio",
            "public.aac-audio",
            "org.xiph.flac",
            "public.aiff-audio",
            "public.aifc-audio",
            "com.apple.coreaudio-format",
            "public.mpeg-4",
            "public.mpeg-4-audio",
            "com.apple.quicktime-movie",
        ]
        #expect(Set(MediaFileCatalog.supportedContentTypeIdentifiers) == expected)
        #expect(MediaFileCatalog.supportedContentTypeIdentifiers.count == expected.count)
        let types = Set(MediaFileCatalog.allowedContentTypes.map(\.identifier))
        #expect(types == expected)
    }

    @Test(arguments: [
        "https://example.com/audio.mp3",
        "syrup://start",
        "file://remote.host/path/audio.mp3",
        "file://user:pass@localhost/tmp/audio.mp3",
        "file:///tmp/audio.mp3?download=1",
        "file:///tmp/audio.mp3#section",
        "file:///tmp/document.txt",
        "file:///tmp/archive.zip",
        "file:///tmp/video.mkv",
        "file:///tmp/audio.ogg",
        "file:///tmp/audio.bwf",
        "file:///tmp/audio.mpga",
        "file:///tmp/noextension",
    ])
    func catalogRejectsUnsupportedSchemesHostsComponentsAndSuffixes(rawURL: String) throws {
        let url = try #require(URL(string: rawURL))
        #expect(throws: MediaFileError.unsupportedFile) {
            try MediaFileCatalog.validateLocalFileURL(url)
        }
    }

    @Test func identityProbeRejectsDirectoryPackageZeroBytesMissingAndUnreadableFiles() throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupMediaValidation")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Directory disguised with a media suffix.
        let disguisedDir = dir.appending(path: "folder.mp3", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: disguisedDir, withIntermediateDirectories: true)
        #expect(throws: MediaFileError.unsupportedFile) {
            _ = try MediaFileIdentity.probe(url: disguisedDir)
        }

        // 2. Zero-byte regular file.
        let emptyFile = dir.appending(path: "empty.wav")
        try Data().write(to: emptyFile)
        #expect(throws: MediaFileError.unreadableFile) {
            _ = try MediaFileIdentity.probe(url: emptyFile)
        }

        // 3. Missing file.
        let missingFile = dir.appending(path: "missing.m4a")
        #expect(throws: MediaFileError.unreadableFile) {
            _ = try MediaFileIdentity.probe(url: missingFile)
        }

        // 4. Unreadable file (chmod 000, skipped only if running as root where open still succeeds).
        if geteuid() != 0 {
            let lockedFile = dir.appending(path: "locked.wav")
            try Data("abcd".utf8).write(to: lockedFile)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedFile.path(percentEncoded: false))
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockedFile.path(percentEncoded: false))
            }
            #expect(throws: MediaFileError.unreadableFile) {
                _ = try MediaFileIdentity.probe(url: lockedFile)
            }
        }
    }

    @Test func defaultLimitsMatchSixtyMinuteCeilingAndCheckedFrameBudget() throws {
        #expect(MediaFileLimits.default.maximumDurationSeconds == 3_600)
        #expect(MediaFileLimits.default.maximumFrames == 57_600_000)
        #expect(MediaFileLimits.default.chunkFrameCount == 4_096)
        #expect(MediaFileLimits.default.maximumBlockByteCount == 1_048_576)

        // Known duration: 60 min allowed, 60 min + 1 ms and 4 hours rejected.
        try MediaFileLimits.default.validateKnownDuration(3_600)
        #expect(throws: MediaFileError.durationLimitExceeded) {
            try MediaFileLimits.default.validateKnownDuration(3_600.001)
        }
        #expect(throws: MediaFileError.durationLimitExceeded) {
            try MediaFileLimits.default.validateKnownDuration(14_400)
        }

        // Checked frame budget: exact limit passes, one frame over fails without mutating count.
        var budget = MediaFileFrameBudget(maximumFrames: 8_192)
        try budget.consume(4_096)
        try budget.consume(4_096)
        #expect(budget.consumedFrames == 8_192)
        #expect(throws: MediaFileError.durationLimitExceeded) {
            try budget.consume(1)
        }
        #expect(budget.consumedFrames == 8_192)

        // Integer overflow is caught safely.
        var maxBudget = MediaFileFrameBudget(maximumFrames: Int64.max)
        try maxBudget.consume(10)
        #expect(throws: MediaFileError.decodeFailed) {
            try maxBudget.consume(-1)
        }
    }

    @Test func corruptMediaAndOverLimitKnownDurationFailBeforeFirstPull() async throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupMediaCorrupt")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Corrupt bytes with valid extension.
        let corruptURL = dir.appending(path: "corrupt.mp3")
        try Data(repeating: 0xAB, count: 4_096).write(to: corruptURL)
        let corruptReader = AssetAudioReader(url: corruptURL)
        defer { Task { await corruptReader.close() } }
        await #expect(throws: MediaFileError.decodeFailed) {
            _ = try await corruptReader.prepare()
        }
        #expect(await corruptReader.outcome() == .failed(.decodeFailed))
        await corruptReader.close()

        // Known duration over limit fails in prepare() before any pull.
        let wavURL = dir.appending(path: "one-second.wav")
        try MediaFixtures.writeWAV(to: wavURL, sampleRate: 16_000, channels: 1, frameCount: 16_000)
        let shortLimit = MediaFileLimits(maximumDurationSeconds: 0.5, maximumFrames: 8_000)
        let overLimitReader = AssetAudioReader(url: wavURL, limits: shortLimit)
        await #expect(throws: MediaFileError.durationLimitExceeded) {
            _ = try await overLimitReader.prepare()
        }
        #expect(await overLimitReader.outcome() == .failed(.durationLimitExceeded))
        await overLimitReader.close()
    }

    @Test func frameBudgetEnforcesExactLimitVsOneFrameOverWhenMetadataAllowanceIsHigher() async throws {
        let dir = try MediaFixtures.makeTemporaryDirectory(prefix: "SyrupMediaBudget")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Exact-limit file (4,000 frames at 16 kHz) reaches EOF cleanly.
        let exactURL = dir.appending(path: "exact.wav")
        try MediaFixtures.writeWAV(to: exactURL, sampleRate: 16_000, channels: 1, frameCount: 4_000)
        let budgetLimits = MediaFileLimits(
            maximumDurationSeconds: 3_600,
            maximumFrames: 4_000,
            chunkFrameCount: 1_024
        )
        let exactReader = AssetAudioReader(url: exactURL, limits: budgetLimits)
        _ = try await exactReader.prepare()
        var exactFrames: Int64 = 0
        while let chunk = try await exactReader.next() {
            exactFrames += Int64(chunk.frameLength)
        }
        #expect(exactFrames == 4_000)
        #expect(await exactReader.outcome() == .completed(frameCount: 4_000))
        await exactReader.close()

        // One frame over (4,001 frames) fails before yielding the over-budget block.
        let overURL = dir.appending(path: "over-by-one.wav")
        try MediaFixtures.writeWAV(to: overURL, sampleRate: 16_000, channels: 1, frameCount: 4_001)
        let overReader = AssetAudioReader(url: overURL, limits: budgetLimits)
        _ = try await overReader.prepare()
        await #expect(throws: MediaFileError.durationLimitExceeded) {
            while try await overReader.next() != nil {}
        }
        #expect(await overReader.outcome() == .failed(.durationLimitExceeded))
        await overReader.close()
    }

    @Test func assetErrorClassificationMapsProtectedUnreadableAndCorruptDistinctly() {
        #expect(AssetAudioReader.classifyAssetError(NSError(
            domain: AVFoundationErrorDomain,
            code: AVError.contentIsNotAuthorized.rawValue
        )) == .protectedMedia)
        #expect(AssetAudioReader.classifyAssetError(NSError(
            domain: AVFoundationErrorDomain,
            code: AVError.applicationIsNotAuthorized.rawValue
        )) == .protectedMedia)
        #expect(AssetAudioReader.classifyAssetError(NSError(
            domain: AVFoundationErrorDomain,
            code: AVError.fileFormatNotRecognized.rawValue
        )) == .decodeFailed)
        #expect(AssetAudioReader.classifyAssetError(NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadNoPermissionError
        )) == .unreadableFile)
    }

    @Test func nonFiniteSampleSanitizerReplacesNaNAndInfinityWithZero() throws {
        let buffer = try #require(AVAudioPCMBuffer(
            pcmFormat: AssetAudioReader.canonicalFormat,
            frameCapacity: 5
        ))
        buffer.frameLength = 5
        let channel = try #require(buffer.floatChannelData?[0])
        channel[0] = 0.25
        channel[1] = .nan
        channel[2] = .infinity
        channel[3] = -.infinity
        channel[4] = -0.5

        AssetAudioReader.sanitizeNonFiniteSamples(in: buffer)

        #expect(channel[0] == 0.25)
        #expect(channel[1] == 0)
        #expect(channel[2] == 0)
        #expect(channel[3] == 0)
        #expect(channel[4] == -0.5)
    }
}
