import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Content-free errors for local audio/video file validation and decoding.
/// Never carries file paths, filenames, URLs, or framework error descriptions.
enum MediaFileError: Error, Equatable, Sendable {
    case multipleOrMixedItems
    case unsupportedFile
    case unreadableFile
    case protectedMedia
    case noAudioTrack
    case emptyAudioTrack
    case decodeFailed
    case durationLimitExceeded
}

/// Supported local media formats and URL validation rules shared by the open panel,
/// Finder registration, and the in-memory decoder.
enum MediaFileCatalog {
    struct Entry: Equatable, Sendable {
        let extensions: [String]
        let contentTypeIdentifiers: [String]
    }

    static let entries: [Entry] = [
        Entry(extensions: ["mp3"], contentTypeIdentifiers: ["public.mp3"]),
        Entry(extensions: ["wav", "wave"], contentTypeIdentifiers: ["com.microsoft.waveform-audio"]),
        Entry(extensions: ["m4a"], contentTypeIdentifiers: ["com.apple.m4a-audio"]),
        Entry(extensions: ["aac"], contentTypeIdentifiers: ["public.aac-audio"]),
        Entry(extensions: ["flac"], contentTypeIdentifiers: ["org.xiph.flac"]),
        Entry(extensions: ["aif", "aiff"], contentTypeIdentifiers: ["public.aiff-audio"]),
        Entry(extensions: ["aifc"], contentTypeIdentifiers: ["public.aifc-audio"]),
        Entry(extensions: ["caf"], contentTypeIdentifiers: ["com.apple.coreaudio-format"]),
        Entry(extensions: ["mp4"], contentTypeIdentifiers: ["public.mpeg-4", "public.mpeg-4-audio"]),
        Entry(extensions: ["mov"], contentTypeIdentifiers: ["com.apple.quicktime-movie"]),
    ]

    /// Concrete UTIs registered in `Info.plist` (`CFBundleDocumentTypes`) and offered in `NSOpenPanel`.
    static let supportedContentTypeIdentifiers: [String] = entries.flatMap(\.contentTypeIdentifiers)

    /// Allowed lowercase filename suffixes, enforced independently of system UTI aliases.
    static let allowedFileExtensions: Set<String> = Set(entries.flatMap(\.extensions))

    static var allowedContentTypes: [UTType] {
        supportedContentTypeIdentifiers.compactMap { UTType($0) }
    }

    static func isSupportedExtension(_ pathExtension: String) -> Bool {
        allowedFileExtensions.contains(pathExtension.lowercased())
    }

    /// Validates that `url` is a single absolute local file URL without foreign hosts, credentials,
    /// query, or fragment, and carries one of the supported audio/video suffixes.
    static func validateLocalFileURL(_ url: URL) throws(MediaFileError) {
        guard url.isFileURL else {
            throw .unsupportedFile
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "file" else {
            throw .unsupportedFile
        }
        if let host = components.host, host.isEmpty == false {
            throw .unsupportedFile
        }
        guard components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            throw .unsupportedFile
        }
        let path = url.path(percentEncoded: false)
        guard path.hasPrefix("/") else {
            throw .unsupportedFile
        }
        guard isSupportedExtension(url.pathExtension) else {
            throw .unsupportedFile
        }
    }
}

/// Hard memory and duration ceilings for in-memory file decoding.
struct MediaFileLimits: Equatable, Sendable {
    static let canonicalSampleRate = 16_000
    /// 60 minutes, matching Syrup's maximum recording duration.
    static let defaultMaximumDurationSeconds: Double = 3_600
    /// 60 minutes at 16 kHz mono (`3,600 * 16,000`).
    static let defaultMaximumFrames: Int64 = 57_600_000
    /// 256 ms of 16 kHz mono Float32 PCM (`16 KiB`).
    static let defaultChunkFrameCount = 4_096
    /// Maximum single decoded sample block (`1 MiB`).
    static let defaultMaximumBlockByteCount = 1_048_576

    static let `default` = MediaFileLimits()

    let maximumDurationSeconds: Double
    let maximumFrames: Int64
    let chunkFrameCount: Int
    let maximumBlockByteCount: Int

    init(
        maximumDurationSeconds: Double = MediaFileLimits.defaultMaximumDurationSeconds,
        maximumFrames: Int64 = MediaFileLimits.defaultMaximumFrames,
        chunkFrameCount: Int = MediaFileLimits.defaultChunkFrameCount,
        maximumBlockByteCount: Int = MediaFileLimits.defaultMaximumBlockByteCount
    ) {
        self.maximumDurationSeconds = maximumDurationSeconds
        self.maximumFrames = maximumFrames
        self.chunkFrameCount = max(1, chunkFrameCount)
        self.maximumBlockByteCount = max(4, maximumBlockByteCount)
    }

    func validateKnownDuration(_ seconds: Double) throws(MediaFileError) {
        guard seconds.isFinite, seconds >= 0 else { return }
        if seconds > maximumDurationSeconds {
            throw .durationLimitExceeded
        }
    }
}

/// Checked frame budget enforced before yielding any decoded PCM chunk.
struct MediaFileFrameBudget: Equatable, Sendable {
    let maximumFrames: Int64
    private(set) var consumedFrames: Int64 = 0

    init(maximumFrames: Int64) {
        self.maximumFrames = maximumFrames
    }

    mutating func consume(_ frames: Int) throws(MediaFileError) {
        guard frames >= 0 else {
            throw .decodeFailed
        }
        let delta = Int64(frames)
        let (next, overflow) = consumedFrames.addingReportingOverflow(delta)
        guard overflow == false, next <= maximumFrames else {
            throw .durationLimitExceeded
        }
        consumedFrames = next
    }
}

/// Path-free transient identity of an opened local file, used only to verify that the file did not
/// change mid-read or before a single Apple fallback pass. Never persisted or logged.
struct MediaFileIdentity: Equatable, Sendable {
    let deviceID: Int64
    let inode: UInt64
    let fileSize: Int64
    let modificationSeconds: Int64
    let modificationNanoseconds: Int64

    /// Probes the local regular non-package file via read-only `open` + `fstat` without reading bytes.
    static func probe(url: URL) throws(MediaFileError) -> MediaFileIdentity {
        try MediaFileCatalog.validateLocalFileURL(url)
        let path = url.path(percentEncoded: false)
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        if values?.isPackage == true || values?.isDirectory == true {
            throw .unsupportedFile
        }

        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else {
            let err = errno
            if err == EISDIR {
                throw .unsupportedFile
            }
            throw .unreadableFile
        }
        defer { Darwin.close(fd) }

        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else {
            throw .unreadableFile
        }
        let fileType = info.st_mode & S_IFMT
        if fileType == S_IFDIR {
            throw .unsupportedFile
        }
        guard fileType == S_IFREG else {
            throw .unsupportedFile
        }
        guard info.st_size > 0 else {
            throw .unreadableFile
        }
        return MediaFileIdentity(
            deviceID: Int64(info.st_dev),
            inode: UInt64(info.st_ino),
            fileSize: Int64(info.st_size),
            modificationSeconds: Int64(info.st_mtimespec.tv_sec),
            modificationNanoseconds: Int64(info.st_mtimespec.tv_nsec)
        )
    }
}

/// Terminal read state tracked by one single-pass reader so a consumer that catches a source error
/// or exits before EOF cannot turn a partial decode into a successful transcript.
enum MediaFileReadOutcome: Equatable, Sendable {
    case reading
    case completed(frameCount: Int64)
    case failed(MediaFileError)
    case cancelled
}

/// One single-pass, demand-driven audio reader for a local file.
/// Initially inert until `prepare(expectedIdentity:)` is called; audio decoding stays lazy until
/// the first `next()` pull.
protocol MediaAudioReading: Sendable {
    func prepare(expectedIdentity: MediaFileIdentity?) async throws -> MediaFileIdentity
    func next() async throws -> AVAudioPCMBuffer?
    func outcome() async -> MediaFileReadOutcome
    func cancel() async
    func close() async
}

extension MediaAudioReading {
    func prepare() async throws -> MediaFileIdentity {
        try await prepare(expectedIdentity: nil)
    }
}

/// Creates one fresh, initially inert reader per transcription attempt.
protocol MediaAudioReaderFactory: Sendable {
    func makeReader(for url: URL) -> any MediaAudioReading
}
