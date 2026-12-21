import AVFoundation
import CoreMedia
import Foundation

/// Injectable hooks for security-scoped access and file-identity probing.
/// Production uses the real URL/POSIX calls; tests can observe access balancing or simulate
/// mid-read replacement without touching real permissions.
struct MediaFileAccessHooks: Sendable {
    let startSecurityScopedAccess: @Sendable (URL) -> Bool
    let stopSecurityScopedAccess: @Sendable (URL) -> Void
    let probeIdentity: @Sendable (URL) throws(MediaFileError) -> MediaFileIdentity

    static let live = MediaFileAccessHooks(
        startSecurityScopedAccess: { $0.startAccessingSecurityScopedResource() },
        stopSecurityScopedAccess: { $0.stopAccessingSecurityScopedResource() },
        probeIdentity: { url throws(MediaFileError) in
            try MediaFileIdentity.probe(url: url)
        }
    )
}

struct AssetAudioReaderFactory: MediaAudioReaderFactory {
    let limits: MediaFileLimits

    init(limits: MediaFileLimits = .default) {
        self.limits = limits
    }

    func makeReader(for url: URL) -> any MediaAudioReading {
        AssetAudioReader(url: url, limits: limits)
    }
}

/// Actor-confined, read-only, demand-driven in-memory audio decoder backed by `AVAssetReader`.
///
/// Decodes only the first audio track of one local file into owned `16 kHz` mono `Float32`
/// non-interleaved PCM chunks of at most `limits.chunkFrameCount` frames (`4,096` frames / 256 ms
/// / 16 KiB). Keeps at most one current sample buffer in memory and falls back in memory to
/// `AVAudioConverter` when a track cannot decode directly to canonical PCM.
actor AssetAudioReader: MediaAudioReading {
    static let canonicalFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: Double(MediaFileLimits.canonicalSampleRate),
        channels: 1,
        interleaved: false
    )!

    private static func makeCanonicalOutputSettings() -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: MediaFileLimits.canonicalSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: true,
        ]
    }

    private static func makeNativePCMOutputSettings() -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
        ]
    }

    private let url: URL
    private let limits: MediaFileLimits
    private let accessHooks: MediaFileAccessHooks
    private let forceConverterFallback: Bool
    private let makeFallbackConverter: @Sendable () -> any PCMBufferConverting

    private var didStartSecurityScopedAccess = false
    private var openedIdentity: MediaFileIdentity?
    private var asset: AVURLAsset?
    private var audioTrack: AVAssetTrack?
    private var reader: AVAssetReader?
    private var provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>?

    private var isPrepared = false
    private var isPulling = false
    private var isCancelled = false
    private var isClosed = false
    private var terminalOutcome: MediaFileReadOutcome = .reading
    private var frameBudget: MediaFileFrameBudget

    // Direct canonical path state (at most one active sample buffer + offset).
    private var pendingCanonicalSample: CMReadySampleBuffer<CMReadOnlyDataBlockBuffer>?
    private var pendingCanonicalOffset = 0

    // In-memory AVAudioConverter fallback state.
    private var usingConverterFallback = false
    private var fallbackConverter: (any PCMBufferConverting)?
    private var fallbackPendingBuffers: [AVAudioPCMBuffer] = []
    private var fallbackPendingOffset = 0
    private var fallbackReaderReachedEOF = false

    init(
        url: URL,
        limits: MediaFileLimits = .default,
        accessHooks: MediaFileAccessHooks = .live,
        forceConverterFallback: Bool = false,
        makeFallbackConverter: @escaping @Sendable () -> any PCMBufferConverting = {
            InMemoryPCMConverter(targetFormat: AssetAudioReader.canonicalFormat)
        }
    ) {
        self.url = url
        self.limits = limits
        self.accessHooks = accessHooks
        self.forceConverterFallback = forceConverterFallback
        self.makeFallbackConverter = makeFallbackConverter
        self.frameBudget = MediaFileFrameBudget(maximumFrames: limits.maximumFrames)
    }

    func prepare(expectedIdentity: MediaFileIdentity? = nil) async throws -> MediaFileIdentity {
        if isCancelled || Task.isCancelled {
            markCancelled()
            throw CancellationError()
        }
        guard isClosed == false else {
            try fail(.unreadableFile)
        }
        if isPrepared, let openedIdentity {
            if let expectedIdentity, openedIdentity != expectedIdentity {
                try fail(.unreadableFile)
            }
            return openedIdentity
        }

        do {
            try MediaFileCatalog.validateLocalFileURL(url)
        } catch {
            try fail(error)
        }

        if didStartSecurityScopedAccess == false {
            didStartSecurityScopedAccess = accessHooks.startSecurityScopedAccess(url)
        }

        let identity: MediaFileIdentity
        do {
            identity = try accessHooks.probeIdentity(url)
        } catch {
            try fail(error)
        }

        if let expectedIdentity, identity != expectedIdentity {
            try fail(.unreadableFile)
        }
        openedIdentity = identity

        if isCancelled || Task.isCancelled {
            markCancelled()
            throw CancellationError()
        }

        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue),
            AVURLAssetShouldSupportAliasDataReferencesKey: false,
        ])
        self.asset = asset

        let hasProtectedContent: Bool
        let isReadable: Bool
        let containerDuration: CMTime
        let tracks: [AVAssetTrack]
        do {
            hasProtectedContent = try await asset.load(.hasProtectedContent)
            try checkNotCancelled()
            if hasProtectedContent {
                try fail(.protectedMedia)
            }

            isReadable = try await asset.load(.isReadable)
            try checkNotCancelled()
            if isReadable == false {
                try fail(.decodeFailed)
            }

            containerDuration = try await asset.load(.duration)
            try checkNotCancelled()
            if containerDuration.isNumeric {
                try limits.validateKnownDuration(containerDuration.seconds)
            }

            tracks = try await asset.loadTracks(withMediaType: .audio)
            try checkNotCancelled()
        } catch is CancellationError {
            markCancelled()
            throw CancellationError()
        } catch let error as MediaFileError {
            try fail(error)
        } catch {
            try fail(Self.classifyAssetError(error))
        }

        guard let firstTrack = tracks.first else {
            try fail(.noAudioTrack)
        }

        do {
            let trackRange = try await firstTrack.load(.timeRange)
            try checkNotCancelled()
            if trackRange.duration.isNumeric {
                try limits.validateKnownDuration(trackRange.duration.seconds)
            }
        } catch is CancellationError {
            markCancelled()
            throw CancellationError()
        } catch let error as MediaFileError {
            try fail(error)
        } catch {
            try fail(Self.classifyAssetError(error))
        }

        // Recheck that the file on disk has not been swapped during metadata inspection.
        do {
            let rechecked = try accessHooks.probeIdentity(url)
            guard rechecked == identity else {
                try fail(.unreadableFile)
            }
        } catch {
            try fail(error)
        }

        audioTrack = firstTrack
        isPrepared = true
        return identity
    }

    func next() async throws -> AVAudioPCMBuffer? {
        try checkNotCancelled()
        guard isClosed == false else {
            try fail(.unreadableFile)
        }
        guard isPulling == false else {
            try fail(.decodeFailed)
        }
        if case .completed = terminalOutcome {
            return nil
        }
        if case .failed(let error) = terminalOutcome {
            throw error
        }

        isPulling = true
        defer { isPulling = false }

        if isPrepared == false {
            _ = try await prepare(expectedIdentity: nil)
        }
        try checkNotCancelled()

        if reader == nil {
            try startReadingLazily()
        }

        if usingConverterFallback {
            return try await nextFromConverterFallback()
        } else {
            return try await nextDirectCanonical()
        }
    }

    func outcome() -> MediaFileReadOutcome {
        terminalOutcome
    }

    func cancel() {
        isCancelled = true
        if terminalOutcome == .reading {
            terminalOutcome = .cancelled
        }
        asset?.cancelLoading()
        reader?.cancelReading()
        clearPendingBuffers()
    }

    func close() {
        guard isClosed == false else { return }
        isClosed = true
        asset?.cancelLoading()
        if let reader, reader.status == .reading {
            reader.cancelReading()
        }
        provider = nil
        reader = nil
        audioTrack = nil
        asset = nil
        fallbackConverter = nil
        clearPendingBuffers()
        stopSecurityScopedAccessIfNeeded()
    }

    // MARK: - Reader startup (direct canonical with in-memory AVAudioConverter fallback)

    private func startReadingLazily() throws {
        guard let asset, let track = audioTrack else {
            try fail(.decodeFailed)
        }

        if forceConverterFallback == false,
           let direct = tryStartReader(asset: asset, track: track, outputSettings: Self.makeCanonicalOutputSettings()) {
            reader = direct.reader
            provider = direct.provider
            usingConverterFallback = false
            return
        }

        guard let fallback = tryStartReader(asset: asset, track: track, outputSettings: Self.makeNativePCMOutputSettings()) else {
            try fail(.decodeFailed)
        }
        reader = fallback.reader
        provider = fallback.provider
        usingConverterFallback = true
        fallbackConverter = makeFallbackConverter()
    }

    private func tryStartReader(
        asset: AVURLAsset,
        track: AVAssetTrack,
        outputSettings: [String: Any]
    ) -> (reader: AVAssetReader, provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>)? {
        do {
            let candidateReader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
            output.alwaysCopiesSampleData = false
            guard candidateReader.canAdd(output) else {
                return nil
            }
            let outputProvider = candidateReader.outputProvider(for: output)
            try candidateReader.start()
            return (candidateReader, outputProvider)
        } catch {
            return nil
        }
    }

    // MARK: - Direct canonical PCM path

    private func nextDirectCanonical() async throws -> AVAudioPCMBuffer? {
        while true {
            try checkNotCancelled()

            if let sample = pendingCanonicalSample {
                let remaining = sample.sampleCount - pendingCanonicalOffset
                if remaining > 0 {
                    let sliceCount = min(limits.chunkFrameCount, remaining)
                    do {
                        try frameBudget.consume(sliceCount)
                    } catch {
                        try fail(error)
                    }

                    guard let buffer = AVAudioPCMBuffer(
                        pcmFormat: Self.canonicalFormat,
                        frameCapacity: AVAudioFrameCount(sliceCount)
                    ) else {
                        try fail(.decodeFailed)
                    }
                    buffer.frameLength = AVAudioFrameCount(sliceCount)

                    do {
                        try sample.copyPCMData(
                            fromRange: pendingCanonicalOffset..<(pendingCanonicalOffset + sliceCount),
                            into: buffer.mutableAudioBufferList
                        )
                    } catch {
                        try fail(.decodeFailed)
                    }

                    Self.sanitizeNonFiniteSamples(in: buffer)
                    pendingCanonicalOffset += sliceCount
                    if pendingCanonicalOffset >= sample.sampleCount {
                        pendingCanonicalSample = nil
                        pendingCanonicalOffset = 0
                    }
                    return buffer
                } else {
                    pendingCanonicalSample = nil
                    pendingCanonicalOffset = 0
                }
            }

            guard let provider else {
                try fail(.decodeFailed)
            }
            let dynamicSample: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>?
            do {
                dynamicSample = try await provider.next()
            } catch is CancellationError {
                markCancelled()
                throw CancellationError()
            } catch {
                if isCancelled || Task.isCancelled {
                    markCancelled()
                    throw CancellationError()
                }
                try fail(.decodeFailed)
            }
            try checkNotCancelled()

            guard let dynamicSample else {
                return try finishAtEOF()
            }

            guard let pcmSample = CMReadySampleBuffer<CMReadOnlyDataBlockBuffer>(dynamicSample) else {
                try fail(.decodeFailed)
            }
            if pcmSample.sampleCount == 0 {
                continue
            }
            try validateCanonicalSample(pcmSample)
            pendingCanonicalSample = pcmSample
            pendingCanonicalOffset = 0
        }
    }

    private func validateCanonicalSample(
        _ sample: CMReadySampleBuffer<CMReadOnlyDataBlockBuffer>
    ) throws {
        let byteCount = sample.content.count
        guard sample.sampleCount > 0,
              byteCount > 0,
              byteCount <= limits.maximumBlockByteCount else {
            try fail(.decodeFailed)
        }
        guard let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(sample.formatDescription) else {
            try fail(.decodeFailed)
        }
        let asbd = asbdPointer.pointee
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isBigEndian = (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0
        // For mono PCM (`mChannelsPerFrame == 1`), interleaved and non-interleaved layouts are
        // identical and AVAssetReader may omit `kAudioFormatFlagIsNonInterleaved`.
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mSampleRate == Double(MediaFileLimits.canonicalSampleRate),
              asbd.mChannelsPerFrame == 1,
              asbd.mBitsPerChannel == 32,
              asbd.mBytesPerFrame == 4,
              isFloat,
              isBigEndian == false else {
            try fail(.decodeFailed)
        }
        let (requiredBytes, overflow) = sample.sampleCount.multipliedReportingOverflow(by: 4)
        guard overflow == false, byteCount >= requiredBytes else {
            try fail(.decodeFailed)
        }
    }

    // MARK: - In-memory AVAudioConverter fallback path

    private func nextFromConverterFallback() async throws -> AVAudioPCMBuffer? {
        while true {
            try checkNotCancelled()

            if let chunk = try popNextFallbackChunk() {
                return chunk
            }

            if fallbackReaderReachedEOF {
                return try finishAtEOF()
            }

            guard let provider else {
                try fail(.decodeFailed)
            }
            let dynamicSample: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>?
            do {
                dynamicSample = try await provider.next()
            } catch is CancellationError {
                markCancelled()
                throw CancellationError()
            } catch {
                if isCancelled || Task.isCancelled {
                    markCancelled()
                    throw CancellationError()
                }
                try fail(.decodeFailed)
            }
            try checkNotCancelled()

            guard let dynamicSample else {
                // Validate completed reader status before draining converter tail so a failed reader
                // never turns partial tail frames into a clean completion.
                try verifyReaderCompleted()
                fallbackReaderReachedEOF = true
                if var converter = fallbackConverter {
                    do {
                        let tailBuffers = try converter.finish()
                        fallbackConverter = converter
                        for buffer in tailBuffers where buffer.frameLength > 0 {
                            fallbackPendingBuffers.append(buffer)
                        }
                    } catch {
                        try fail(.decodeFailed)
                    }
                }
                continue
            }

            guard let pcmSample = CMReadySampleBuffer<CMReadOnlyDataBlockBuffer>(dynamicSample) else {
                try fail(.decodeFailed)
            }
            if pcmSample.sampleCount == 0 {
                continue
            }
            let byteCount = pcmSample.content.count
            guard pcmSample.sampleCount > 0,
                  byteCount > 0,
                  byteCount <= limits.maximumBlockByteCount else {
                try fail(.decodeFailed)
            }

            guard let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(pcmSample.formatDescription),
                  asbdPointer.pointee.mFormatID == kAudioFormatLinearPCM,
                  asbdPointer.pointee.mSampleRate > 0,
                  asbdPointer.pointee.mChannelsPerFrame > 0 else {
                try fail(.decodeFailed)
            }

            let sourceFormat = AVAudioFormat(cmAudioFormatDescription: pcmSample.formatDescription)
            guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0 else {
                try fail(.decodeFailed)
            }
            guard let nativeBuffer = AVAudioPCMBuffer(
                pcmFormat: sourceFormat,
                frameCapacity: AVAudioFrameCount(pcmSample.sampleCount)
            ) else {
                try fail(.decodeFailed)
            }
            nativeBuffer.frameLength = AVAudioFrameCount(pcmSample.sampleCount)

            do {
                try pcmSample.copyPCMData(
                    fromRange: 0..<pcmSample.sampleCount,
                    into: nativeBuffer.mutableAudioBufferList
                )
            } catch {
                try fail(.decodeFailed)
            }

            guard var converter = fallbackConverter else {
                try fail(.decodeFailed)
            }
            do {
                let converted = try converter.convert(nativeBuffer)
                fallbackConverter = converter
                for buffer in converted where buffer.frameLength > 0 {
                    fallbackPendingBuffers.append(buffer)
                }
            } catch {
                try fail(.decodeFailed)
            }
        }
    }

    private func popNextFallbackChunk() throws -> AVAudioPCMBuffer? {
        while fallbackPendingBuffers.isEmpty == false {
            let head = fallbackPendingBuffers[0]
            let totalFrames = Int(head.frameLength)
            let remaining = totalFrames - fallbackPendingOffset
            if remaining <= 0 {
                fallbackPendingBuffers.removeFirst()
                fallbackPendingOffset = 0
                continue
            }

            let sliceCount = min(limits.chunkFrameCount, remaining)
            do {
                try frameBudget.consume(sliceCount)
            } catch {
                try fail(error)
            }

            guard let chunk = AVAudioPCMBuffer(
                pcmFormat: Self.canonicalFormat,
                frameCapacity: AVAudioFrameCount(sliceCount)
            ),
                  let sourceChannel = head.floatChannelData?[0],
                  let destChannel = chunk.floatChannelData?[0] else {
                try fail(.decodeFailed)
            }
            chunk.frameLength = AVAudioFrameCount(sliceCount)
            destChannel.update(from: sourceChannel.advanced(by: fallbackPendingOffset), count: sliceCount)
            Self.sanitizeNonFiniteSamples(in: chunk)

            fallbackPendingOffset += sliceCount
            if fallbackPendingOffset >= totalFrames {
                fallbackPendingBuffers.removeFirst()
                fallbackPendingOffset = 0
            }
            return chunk
        }
        return nil
    }

    // MARK: - Completion, cancellation, error classification

    private func verifyReaderCompleted() throws {
        guard let reader else {
            try fail(.decodeFailed)
        }
        switch reader.status {
        case .completed:
            break
        case .cancelled:
            markCancelled()
            throw CancellationError()
        case .failed, .reading, .unknown:
            try fail(.decodeFailed)
        @unknown default:
            try fail(.decodeFailed)
        }
    }

    private func finishAtEOF() throws -> AVAudioPCMBuffer? {
        try verifyReaderCompleted()

        // Verify the file was not replaced or modified while being decoded.
        if let openedIdentity {
            do {
                let current = try accessHooks.probeIdentity(url)
                guard current == openedIdentity else {
                    try fail(.unreadableFile)
                }
            } catch {
                try fail(error)
            }
        }

        guard frameBudget.consumedFrames > 0 else {
            try fail(.emptyAudioTrack)
        }

        terminalOutcome = .completed(frameCount: frameBudget.consumedFrames)
        return nil
    }

    private func checkNotCancelled() throws {
        if isCancelled || Task.isCancelled {
            markCancelled()
            throw CancellationError()
        }
    }

    private func markCancelled() {
        isCancelled = true
        if terminalOutcome == .reading {
            terminalOutcome = .cancelled
        }
        clearPendingBuffers()
    }

    private func fail(_ error: MediaFileError) throws(MediaFileError) -> Never {
        if terminalOutcome == .reading {
            terminalOutcome = .failed(error)
        }
        clearPendingBuffers()
        throw error
    }

    private func clearPendingBuffers() {
        pendingCanonicalSample = nil
        pendingCanonicalOffset = 0
        fallbackPendingBuffers.removeAll(keepingCapacity: false)
        fallbackPendingOffset = 0
    }

    private func stopSecurityScopedAccessIfNeeded() {
        guard didStartSecurityScopedAccess else { return }
        didStartSecurityScopedAccess = false
        accessHooks.stopSecurityScopedAccess(url)
    }

    static func sanitizeNonFiniteSamples(in buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        for index in 0..<count where channel[index].isFinite == false {
            channel[index] = 0
        }
    }

    static func classifyAssetError(_ error: any Error) -> MediaFileError {
        let nsError = error as NSError
        if nsError.domain == AVFoundationErrorDomain,
           let code = AVError.Code(rawValue: nsError.code) {
            switch code {
            case .contentIsNotAuthorized, .applicationIsNotAuthorized, .contentIsUnavailable:
                return .protectedMedia
            case .fileFormatNotRecognized, .failedToParse, .decoderNotFound, .formatUnsupported, .unknown:
                return .decodeFailed
            default:
                break
            }
        }
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileReadNoSuchFileError, NSFileReadNoPermissionError, NSFileNoSuchFileError:
                return .unreadableFile
            default:
                break
            }
        }
        return .decodeFailed
    }
}

protocol PCMBufferConverting {
    mutating func convert(_ buffer: AVAudioPCMBuffer) throws -> [AVAudioPCMBuffer]
    mutating func finish() throws -> [AVAudioPCMBuffer]
}

/// Converts native linear PCM buffers in memory into canonical 16 kHz mono Float32 PCM,
/// enabling stereo/multichannel downmix so no channel is dropped.
private struct InMemoryPCMConverter: PCMBufferConverting {
    private let targetFormat: AVAudioFormat
    private var sourceFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var drainFrameCapacity: AVAudioFrameCount = 4_096

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    mutating func convert(_ buffer: AVAudioPCMBuffer) throws -> [AVAudioPCMBuffer] {
        var outputs: [AVAudioPCMBuffer] = []

        if let existingSource = sourceFormat, Self.formatsMatch(existingSource, buffer.format) == false {
            outputs.append(contentsOf: try finish())
            sourceFormat = nil
            converter = nil
        }

        if Self.formatsMatch(buffer.format, targetFormat) {
            outputs.append(buffer)
            return outputs
        }

        if converter == nil {
            guard let newConverter = AVAudioConverter(from: buffer.format, to: targetFormat) else {
                throw MediaFileError.decodeFailed
            }
            if buffer.format.channelCount > targetFormat.channelCount {
                newConverter.downmix = true
            }
            sourceFormat = buffer.format
            converter = newConverter
        }

        guard let converter else {
            throw MediaFileError.decodeFailed
        }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let outputCapacity = AVAudioFrameCount(max(1, Int(ceil(Double(buffer.frameLength) * ratio)) + 16))
        drainFrameCapacity = max(drainFrameCapacity, outputCapacity)

        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: outputCapacity
        ) else {
            throw MediaFileError.decodeFailed
        }

        let provider = OneShotBufferProvider(buffer: buffer)
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            provider.next(outStatus: outStatus)
        }

        switch status {
        case .haveData, .inputRanDry, .endOfStream:
            if outputBuffer.frameLength > 0 {
                outputs.append(outputBuffer)
            }
            return outputs
        case .error:
            throw MediaFileError.decodeFailed
        @unknown default:
            throw MediaFileError.decodeFailed
        }
    }

    mutating func finish() throws -> [AVAudioPCMBuffer] {
        guard let converter else { return [] }
        var drained: [AVAudioPCMBuffer] = []
        let provider = EndOfStreamProvider()

        while true {
            guard let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: targetFormat,
                frameCapacity: drainFrameCapacity
            ) else {
                throw MediaFileError.decodeFailed
            }
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                provider.next(outStatus: outStatus)
            }
            if outputBuffer.frameLength > 0 {
                drained.append(outputBuffer)
            }
            switch status {
            case .haveData:
                continue
            case .inputRanDry:
                if outputBuffer.frameLength == 0 {
                    return drained
                }
            case .endOfStream:
                return drained
            case .error:
                throw MediaFileError.decodeFailed
            @unknown default:
                throw MediaFileError.decodeFailed
            }
        }
    }

    private static func formatsMatch(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
    }
}

private final class OneShotBufferProvider: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer
    private var supplied = false

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if supplied {
            outStatus.pointee = .noDataNow
            return nil
        }
        supplied = true
        outStatus.pointee = .haveData
        return buffer
    }
}

private final class EndOfStreamProvider: @unchecked Sendable {
    private var signalled = false

    func next(outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if signalled {
            outStatus.pointee = .noDataNow
            return nil
        }
        signalled = true
        outStatus.pointee = .endOfStream
        return nil
    }
}
