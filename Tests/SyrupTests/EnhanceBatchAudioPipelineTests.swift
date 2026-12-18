import AVFoundation
import Foundation
import Testing
@testable import Syrup

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct EnhanceBatchAudioPipelineTests {
    private actor RequestProbe: Transcriber {
        let text: String
        private(set) var enhanceFlags: [Bool] = []
        private(set) var receivedSampleCounts: [Int] = []

        init(text: String) {
            self.text = text
        }

        func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
            enhanceFlags.append(request.enhanceBatchAudio)
            var count = 0
            for try await buffer in audio {
                count += Int(buffer.frameLength)
            }
            receivedSampleCounts.append(count)
            return text
        }
    }

    private final class LevelRecorderCue: RecordingCuePresenting {
        private(set) var levels: [Double] = []
        func apply(_ state: RecordingCueState) {}
        func updateLevel(_ level: Double) { levels.append(level) }
        func updateTranscript(_ text: String) {}
    }

    @Test(arguments: [
        (SpeechEngine.parakeetUltra, "en-US", true),
        (.parakeetRedux, "en-US", true),
        (.cohereTranscribe2Nano, "en-US", true),
        (.cohereTranscribe2, "en-US", true),
        (.canaryFlash, "en-US", true),
        (.senseVoiceSmall, "en-US", true),
        (.paraformerLargeZh, "zh-CN", true),
        (.nemotronStreaming, "en-US", false),
        (.parakeetUnifiedEN, "en-US", false),
    ])
    func routingPassesEnhanceFlagOnlyToBatchDownloadedModelsNeverAppleOrStreaming(
        engine: SpeechEngine,
        locale: String,
        expectsEnhancedModel: Bool
    ) async throws {
        let suite = testDomainName("EnhanceRouting-\(engine.rawValue)")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(), name: "Dictate", kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: locale, translationProvider: nil, speechEngine: engine
        )])

        // When setting is OFF, neither Apple preview nor any model gets enhanceBatchAudio.
        settings.enhanceBatchAudio = false
        let appleOff = RequestProbe(text: "apple")
        let modelOff = RequestProbe(text: "model")
        let stateOff = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: appleOff,
            speechModels: [engine: InstalledSpeechModel(transcriber: modelOff, models: FakeParakeetModels(.ready))],
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock()
        )
        stateOff.triggerPressed()
        await Task.yield()
        stateOff.triggerReleased()
        await eventually { stateOff.pipelineState == .idle }
        #expect(await appleOff.enhanceFlags == [false])
        #expect(await modelOff.enhanceFlags == [false])

        // When setting is ON, only batch (non-streaming) models receive enhanceBatchAudio == true;
        // Apple preview and streaming models always receive false.
        settings.enhanceBatchAudio = true
        let appleOn = RequestProbe(text: "apple")
        let modelOn = RequestProbe(text: "model")
        let stateOn = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: appleOn,
            speechModels: [engine: InstalledSpeechModel(transcriber: modelOn, models: FakeParakeetModels(.ready))],
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock()
        )
        stateOn.triggerPressed()
        await Task.yield()
        stateOn.triggerReleased()
        await eventually { stateOn.pipelineState == .idle }
        #expect(await appleOn.enhanceFlags == [false])
        #expect(await modelOn.enhanceFlags == [expectsEnhancedModel])
    }

    @Test func applePrimaryAndFallbackRunsAlwaysReceiveEnhanceFalse() async throws {
        let suite = testDomainName("EnhanceAppleAndFallback")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.enhanceBatchAudio = true

        // 1. Apple primary workflow.
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(), name: "Apple", kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US", translationProvider: nil, speechEngine: .apple
        )])
        let applePrimary = RequestProbe(text: "apple primary")
        let statePrimary = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: applePrimary,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock()
        )
        statePrimary.triggerPressed()
        await Task.yield()
        statePrimary.triggerReleased()
        await eventually { statePrimary.pipelineState == .idle }
        #expect(await applePrimary.enhanceFlags == [false])

        // 2. Batch workflow falling back to Apple because model is not ready.
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(), name: "Fallback", kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US", translationProvider: nil, speechEngine: .parakeetUltra
        )])
        let appleFallback = RequestProbe(text: "apple fallback")
        let modelUnused = RequestProbe(text: "model")
        let stateFallback = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: appleFallback,
            speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: modelUnused, models: FakeParakeetModels(.downloaded))],
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock()
        )
        stateFallback.triggerPressed()
        await Task.yield()
        stateFallback.triggerReleased()
        await eventually { stateFallback.pipelineState == .idle }
        #expect(await appleFallback.enhanceFlags == [false])
        #expect(await modelUnused.enhanceFlags.isEmpty)
    }

    @Test func enhanceBatchAudioIsFrozenAtTriggerBeforeContextCaptureCompletes() async throws {
        let suite = testDomainName("EnhanceFreeze")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(), name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil,
            includeSelectionContext: true, speechEngine: .parakeetUltra
        )])

        // Start with enhanceBatchAudio == false, flip to true while selection capture is still pending.
        settings.enhanceBatchAudio = false
        let reader1 = HoldSelectionReader()
        let model1 = RequestProbe(text: "model")
        let state1 = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: RequestProbe(text: "apple"),
            speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: model1, models: FakeParakeetModels(.ready))],
            transformer: FakeTextTransformer(.success("Done")),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            selectionReader: reader1
        )
        state1.triggerPressed()
        await eventually { reader1.isWaiting }
        settings.enhanceBatchAudio = true
        reader1.resume()
        state1.triggerReleased()
        await eventually { state1.pipelineState == .idle }
        #expect(await model1.enhanceFlags == [false])

        // Start with enhanceBatchAudio == true, flip to false while selection capture is pending.
        settings.enhanceBatchAudio = true
        let reader2 = HoldSelectionReader()
        let model2 = RequestProbe(text: "model")
        let state2 = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: RequestProbe(text: "apple"),
            speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: model2, models: FakeParakeetModels(.ready))],
            transformer: FakeTextTransformer(.success("Done")),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            selectionReader: reader2
        )
        state2.triggerPressed()
        await eventually { reader2.isWaiting }
        settings.enhanceBatchAudio = false
        reader2.resume()
        state2.triggerReleased()
        await eventually { state2.pipelineState == .idle }
        #expect(await model2.enhanceFlags == [true])
    }

    @Test func pauseTransformationAndRawAudioMetersStayUntouchedWhenEnhanceBatchAudioIsOn() async throws {
        let suite = testDomainName("EnhancePauseAndMeters")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.enhanceBatchAudio = true
        settings.transformsOnPause = true
        settings.showRecordingCue = true
        settings.translationProvider = .appleOnDevice
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(), name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: .appleOnDevice, speechEngine: .apple
        )])

        let recorder = ScriptedAudioRecorder()
        let apple = RequestProbe(text: "hello")
        let cue = LevelRecorderCue()
        let clock = ManualRecordingClock()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: apple,
            transformer: FakeTextTransformer(.success("Hello")),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: clock,
            recordingCue: cue
        )

        state.triggerPressed()
        await eventually { recorder.isStreaming }
        // Feed a quiet buffer (amplitude 0.001 => ~-60 dBFS, well below -45 dBFS release-tail floor).
        // Raw AudioLevelTap must still report a quiet level, never boosted by enhanceBatchAudio.
        recorder.emit(amplitude: 0.001, frames: 4_096)
        await eventually { cue.levels.isEmpty == false }
        #expect((cue.levels.last ?? 1.0) < 0.1)

        // Advance past minimumHold (300ms) and quiet pause duration (300ms), then release.
        clock.advance(by: .milliseconds(400))
        state.triggerReleased()
        await eventually { state.pipelineState == .idle }

        // Both final Apple transcription and any pause snapshot received enhanceBatchAudio == false.
        let flags = await apple.enhanceFlags
        #expect(flags.isEmpty == false)
        #expect(flags.allSatisfy { $0 == false })
    }
}

@MainActor
private final class HoldSelectionReader: SelectionReading {
    private var continuation: CheckedContinuation<RunSelectionCapture, Never>?
    var isWaiting: Bool { continuation != nil }

    func captureForRun(processID: pid_t?) async -> RunSelectionCapture {
        await withCheckedContinuation { continuation = $0 }
    }

    func resume() {
        continuation?.resume(returning: RunSelectionCapture(selection: .text("ctx")))
        continuation = nil
    }
}

@MainActor
private final class ScriptedAudioRecorder: AudioRecording {
    var onFailure: (@MainActor (Error) -> Void)?
    private var continuation: AudioBufferSequence.Continuation?
    var isStreaming: Bool { continuation != nil }

    func start() async throws -> AudioBufferSequence {
        let (stream, continuation) = AudioBufferSequence.makeStream()
        self.continuation = continuation
        return stream
    }

    func emit(amplitude: Float, frames: Int) {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let channel = buffer.floatChannelData![0]
        for index in 0..<frames {
            channel[index] = amplitude * sin(Float(index) * 0.15)
        }
        continuation?.yield(buffer)
    }

    func finish() async throws {
        continuation?.finish()
        continuation = nil
    }

    func stop() {
        continuation?.finish()
        continuation = nil
    }
}
