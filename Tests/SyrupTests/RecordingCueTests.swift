import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import Syrup

// MARK: - LevelSmoother

struct LevelSmootherTests {
    @Test
    func silenceStaysAtZero() {
        var smoother = LevelSmoother()

        for _ in 0..<10 {
            #expect(smoother.process(rms: 0) == 0)
        }
    }

    @Test
    func loudInputApproachesFullLevel() {
        var smoother = LevelSmoother()
        var level = 0.0

        // 0.4 RMS is about -8 dB, the normalization ceiling.
        for _ in 0..<20 {
            level = smoother.process(rms: 0.4)
        }

        #expect(level > 0.95)
    }

    @Test
    func attackIsFasterThanRelease() {
        var rising = LevelSmoother()
        let riseStep = rising.process(rms: 0.4)

        var falling = LevelSmoother()
        var level = 0.0
        for _ in 0..<20 {
            level = falling.process(rms: 0.4)
        }
        let fallStep = level - falling.process(rms: 0)

        #expect(riseStep > fallStep)
    }

    @Test
    func normalizationClampsToUnitRange() {
        let quiet = LevelSmoother.normalizedLevel(
            rms: 0.0001,
            floorDecibels: -50,
            ceilingDecibels: -8
        )
        let loud = LevelSmoother.normalizedLevel(
            rms: 1.0,
            floorDecibels: -50,
            ceilingDecibels: -8
        )
        let middle = LevelSmoother.normalizedLevel(
            rms: 0.035,
            floorDecibels: -50,
            ceilingDecibels: -8
        )

        #expect(quiet == 0)
        #expect(loud == 1)
        #expect(middle > 0.4 && middle < 0.8)
    }
}

// MARK: - Buffer RMS

struct AudioBufferRMSTests {
    @Test
    func constantSignalReportsItsAmplitude() throws {
        let buffer = try makeConstantBuffer(sampleValue: 0.5, frameCount: 512)

        let rms = try #require(buffer.rmsLevel)
        #expect(abs(rms - 0.5) < 0.0001)
    }

    @Test
    func emptyBufferReportsNoLevel() throws {
        let buffer = try makeConstantBuffer(sampleValue: 0, frameCount: 0)

        #expect(buffer.rmsLevel == nil)
    }
}

// MARK: - AudioLevelTap

struct AudioLevelTapTests {
    @Test
    func forwardsEveryBufferAndReportsLevels() async throws {
        let (source, continuation) = AudioBufferSequence.makeStream()
        let levels = LevelSink()

        let tapped = AudioLevelTap.attach(to: source) { level in
            levels.append(level.smoothed)
        }

        let bufferCount = 3
        for _ in 0..<bufferCount {
            continuation.yield(try makeConstantBuffer(sampleValue: 0.25, frameCount: 256))
        }
        continuation.finish()

        var forwarded = 0
        for try await buffer in tapped {
            #expect(buffer.frameLength == 256)
            forwarded += 1
        }

        #expect(forwarded == bufferCount)
        #expect(levels.values.count == bufferCount)
        #expect(levels.values.allSatisfy { $0 > 0 })
    }

    @Test(arguments: [16_000.0, 24_000.0, 44_100.0, 48_000.0, 96_000.0])
    func reportsExact20msDurationAcrossStandardSampleRates(sampleRate: Double) async throws {
        let (source, continuation) = AudioBufferSequence.makeStream()
        let durations = Mutex<[Duration]>([])

        let tapped = AudioLevelTap.attach(to: source) { level in
            durations.withLock { $0.append(level.duration) }
        }

        let frames = AudioQueueCaptureSession.bufferFrameCount(sampleRate: sampleRate)
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        continuation.yield(buffer)
        continuation.finish()

        for try await _ in tapped {}
        #expect(durations.withLock { $0 } == [.milliseconds(20)])
    }
}

// MARK: - TranscriptTypewriter

struct TranscriptTypewriterTests {
    @Test
    func typesTowardTargetProgressively() {
        var typewriter = TranscriptTypewriter()
        typewriter.target = "hello world, this is a longer sentence"

        var previousCount = 0
        var steps = 0
        while typewriter.advance() {
            #expect(typewriter.displayed.count > previousCount)
            #expect(typewriter.target.hasPrefix(typewriter.displayed))
            previousCount = typewriter.displayed.count
            steps += 1
            #expect(steps < 100)
        }

        #expect(typewriter.displayed == typewriter.target)
        #expect(steps > 1)
    }

    @Test
    func rewrittenTargetSnapsToCommonPrefixThenRetypes() {
        var typewriter = TranscriptTypewriter()
        typewriter.target = "hello world"
        while typewriter.advance() {}
        #expect(typewriter.displayed == "hello world")

        typewriter.target = "hello there, friend"
        let snapped = typewriter.advance()
        #expect(snapped)
        #expect(typewriter.displayed == "hello ")

        while typewriter.advance() {}
        #expect(typewriter.displayed == "hello there, friend")
    }

    @Test
    func caughtUpTypewriterReportsNoWork() {
        var typewriter = TranscriptTypewriter()
        let idleAdvance = typewriter.advance()
        #expect(idleAdvance == false)

        typewriter.target = "hi"
        while typewriter.advance() {}
        let caughtUpAdvance = typewriter.advance()
        #expect(caughtUpAdvance == false)
    }

    @Test
    func resetClearsDisplayedAndTarget() {
        var typewriter = TranscriptTypewriter()
        typewriter.target = "hello"
        while typewriter.advance() {}

        typewriter.reset()

        #expect(typewriter.displayed.isEmpty)
        #expect(typewriter.target.isEmpty)
        let advanceAfterReset = typewriter.advance()
        #expect(advanceAfterReset == false)
    }
}

// MARK: - AppState presentation

@MainActor
struct RecordingCuePresentationTests {
    @Test
    func cueMirrorsSuccessfulRunLifecycle() async {
        let cue = SpyRecordingCue()
        let state = makeCueState(recordingCue: cue)

        state.triggerPressed()
        await waitFor { cue.states.first == .recording(caption: nil) }

        state.triggerReleased()
        await waitFor { state.pipelineState == .idle && cue.states.last == .hidden }

        #expect(cue.states.first == .recording(caption: nil))
        #expect(cue.states.contains(.processing))
        #expect(cue.states.contains(.success))
        #expect(cue.states.last == .hidden)
    }

    @Test
    func cueReceivesPartialTranscripts() async {
        let cue = SpyRecordingCue()
        let state = makeCueState(recordingCue: cue)

        state.triggerPressed()
        state.triggerReleased()
        await waitFor { cue.transcripts.isEmpty == false }

        #expect(cue.transcripts.contains("bom dia, tudo bem?"))
    }

    @Test
    func cueHidesOnCancelWithoutSuccessFlash() async {
        let cue = SpyRecordingCue()
        let state = makeCueState(recordingCue: cue)

        state.triggerPressed()
        await waitFor { cue.states.first == .recording(caption: nil) }

        state.cancelRequested()
        await waitFor { state.pipelineState == .idle }

        #expect(cue.states.last == .hidden)
        #expect(cue.states.contains(.success) == false)
    }

    @Test
    func failedRunShowsErrorStateThenHides() async {
        let cue = SpyRecordingCue()
        let state = makeCueState(
            recordingCue: cue,
            transcriber: FakeTranscriber(.failure(.transcriber))
        )

        state.triggerPressed()
        await waitFor { cue.states.first == .recording(caption: nil) }

        state.triggerReleased()
        await waitFor { state.pipelineState == .idle && cue.states.last == .hidden }

        let sawError = cue.states.contains { state in
            if case .error = state { return true }
            return false
        }
        #expect(sawError)
        #expect(cue.states.contains(.success) == false)
        #expect(cue.states.last == .hidden)
    }

    @Test
    func disabledCueSettingKeepsCueHiddenThroughRun() async {
        let cue = SpyRecordingCue()
        let settings = makeCueTestSettings()
        settings.showRecordingCue = false
        let state = makeCueState(recordingCue: cue, settings: settings)

        state.triggerPressed()
        state.triggerReleased()
        await waitFor { state.pipelineState == .idle }

        #expect(cue.states.isEmpty)
        #expect(cue.transcripts.isEmpty)
        #expect(cue.levels.isEmpty)
    }

    @Test
    func disabledLiveTranscriptKeepsCueButSkipsPartials() async {
        let cue = SpyRecordingCue()
        let settings = makeCueTestSettings()
        settings.showLiveTranscript = false
        let state = makeCueState(recordingCue: cue, settings: settings)

        state.triggerPressed()
        await waitFor { cue.states.first == .recording(caption: nil) }

        state.triggerReleased()
        await waitFor { state.pipelineState == .idle && cue.states.last == .hidden }

        #expect(cue.states.contains(.success))
        #expect(cue.transcripts.isEmpty)
    }

    @Test
    func revisionRunShowsRevisionCaption() async {
        let cue = SpyRecordingCue()
        let history = HistoryStore()
        history.append(DictationRecord(
            id: UUID(),
            finishedAt: Date.now,
            transcript: "original dictation",
            output: "previous output",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success
        ))
        let state = makeCueState(recordingCue: cue, history: history)

        state.startRevision()
        await waitFor { cue.states.isEmpty == false }

        #expect(cue.states.first == .recording(caption: "Revising last result"))
    }

    @Test
    func recordingCueControllerPreservesLevelTranscriptAndStartTimeAcrossSameRunCaptionUpdates() async throws {
        let model = RecordingCueModel()
        let controller = RecordingCueController(model: model, typewriterIntervalNanoseconds: 1_000_000)
        defer { controller.apply(.hidden) }

        controller.apply(.recording(caption: nil))
        #expect(model.phase == .recording(caption: nil))
        let initialStartedAt = try #require(model.recordingStartedAt)
        controller.updateLevel(0.68)
        controller.updateTranscript("hello world")
        await waitFor { model.transcript == "hello world" }

        // Same-run caption update (e.g. Hybrid latch) updates ONLY phase caption without resetting wave, transcript, or timer.
        controller.apply(.recording(caption: "Press again to finish"))
        #expect(model.phase == .recording(caption: "Press again to finish"))
        #expect(model.level == 0.68)
        #expect(model.transcript == "hello world")
        #expect(model.recordingStartedAt == initialStartedAt)

        // Transitioning through .processing to a new .recording run performs a full reset.
        controller.apply(.processing)
        #expect(model.phase == .processing)
        controller.apply(.recording(caption: "Next"))
        #expect(model.phase == .recording(caption: "Next"))
        #expect(model.level == 0)
        #expect(model.transcript.isEmpty)
    }

    /// The cue shows one line, cut at its start. However long the dictation, it lays out only the end.
    @Test
    func theCueLaysOutOnlyTheEndOfALongDictation() async {
        let limit = RecordingCueController.maximumPreviewCharacters
        #expect(limit == 300)
        let model = RecordingCueModel()
        let controller = RecordingCueController(model: model, typewriterIntervalNanoseconds: 0)
        defer { controller.apply(.hidden) }
        controller.apply(.recording(caption: nil))

        var shown: [String] = []
        func show(_ text: String) async {
            controller.updateTranscript(text)
            await waitFor {
                if shown.last != model.transcript { shown.append(model.transcript) }
                return model.transcript == String(text.suffix(limit))
            }
        }
        // Up to the limit nothing is cut.
        let atLimit = String(repeating: "a", count: limit - 1) + "b"
        await show(atLimit)
        #expect(model.transcript == atLimit)

        let words = (0..<2_000).map { "word\($0)" }
        let long = words.prefix(1_000).joined(separator: " ")
        await show(long)
        #expect(model.transcript.count == limit)
        #expect(model.transcript.hasSuffix("word999"))

        // More speech moves the end along. It never empties the line or types it again from the start.
        shown = []
        await show(words.joined(separator: " "))
        #expect(model.transcript.hasSuffix("word1999"))
        #expect(shown.isEmpty == false)
        #expect(shown.allSatisfy { $0.count == limit })
    }

    @Test
    func theIdleCueIsBuiltAheadOfTimeOnlyWhenItWillBeUsed() async {
        let cue = SpyRecordingCue()
        let settings = makeCueTestSettings()
        let state = makeCueState(recordingCue: cue, transcriber: FakeTranscriber(.suspended), settings: settings)
        #expect(cue.prewarmCount == 0)

        settings.showRecordingCue = false
        await state.prewarmRecordingCue(after: .zero).value
        #expect(cue.prewarmCount == 0)

        // A run builds the cue itself, and must not share the main actor with this.
        settings.showRecordingCue = true
        state.triggerPressed()
        await state.prewarmRecordingCue(after: .zero).value
        #expect(cue.prewarmCount == 0)
        state.cancelRequested()
        await state.waitForPendingWork()

        await state.prewarmRecordingCue(after: .zero).value
        #expect(cue.prewarmCount == 1)
        #expect(cue.states.last == .hidden)
    }

    @Test
    func recordingCueCaptionReflectsHybridAndModifierLatchesWithBaseCaptions() async {
        let cue = SpyRecordingCue()
        let settings = makeCueTestSettings()
        settings.hotkeyMode = .hybrid
        let secondID = settings.addWorkflow(from: WorkflowTemplate(id: "mail", name: "Mail", kind: .transcribeOnly(cleanup: true)))
        let primaryID = settings.workflowList.workflows[0].id
        settings.setActiveWorkflowID(primaryID)

        let clock = ManualRecordingClock()
        let recorder = LevelRecorder()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.suspended),
            transformer: FakeTextTransformer(.success("ok")),
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster(),
            errorResetDelayNanoseconds: 0,
            feedbackFlashDurationNanoseconds: 0,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: clock,
            recordingCue: cue
        )

        // 1. Default workflow hybrid latch updates cue from nil to "Press again to finish".
        state.triggerPressed()
        await waitFor { recorder.startCount == 1 }
        #expect(cue.states == [.recording(caption: nil)])
        clock.advance(by: .milliseconds(100))
        state.triggerReleased()
        #expect(state.recordingCueCaption == "Press again to finish")
        #expect(cue.states == [.recording(caption: nil), .recording(caption: "Press again to finish")])
        state.cancelRequested()
        await state.waitForPendingWork()

        // 2. Non-active workflow hybrid latch combines workflow name and latch hint.
        state.triggerPressed(workflowID: secondID)
        await waitFor { recorder.startCount == 2 }
        #expect(state.recordingCueCaption == "Mail")
        clock.advance(by: .milliseconds(100))
        state.triggerReleased()
        #expect(state.isHybridRecordingLatched == false)
        state.triggerReleased(workflowID: secondID)
        #expect(state.recordingCueCaption == "Mail · Press again to finish")
        #expect(cue.states.last == .recording(caption: "Mail · Press again to finish"))
        state.cancelRequested()
        await state.waitForPendingWork()

        // 3. Modifier latch updates cue caption live while recording (and combines with workflow name).
        state.triggerPressed(workflowID: nil, runMode: .hold)
        await waitFor { recorder.startCount == 3 }
        state.activeModifierLatchTrigger = .rightCommand
        #expect(state.recordingCueCaption == "Double-tap Right ⌘ to finish")
        #expect(cue.states.last == .recording(caption: "Double-tap Right ⌘ to finish"))
        state.cancelRequested()
        await state.waitForPendingWork()
        #expect(state.activeModifierLatchTrigger == nil)

        state.triggerPressed(workflowID: secondID, runMode: .hold)
        await waitFor { recorder.startCount == 4 }
        state.activeModifierLatchTrigger = .fn
        #expect(state.recordingCueCaption == "Mail · Double-tap Fn to finish")
        state.cancelRequested()
        await state.waitForPendingWork()
    }
}

// MARK: - Helpers

private func makeConstantBuffer(
    sampleValue: Float,
    frameCount: AVAudioFrameCount
) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 48_000,
        channels: 1,
        interleaved: true
    ))
    let buffer = try #require(AVAudioPCMBuffer(
        pcmFormat: format,
        frameCapacity: max(frameCount, 1)
    ))
    buffer.frameLength = frameCount
    if frameCount > 0, let channelData = buffer.floatChannelData {
        for frame in 0..<Int(frameCount) {
            channelData[0][frame] = sampleValue
        }
    }
    return buffer
}

private final class LevelSink: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []

    var values: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ level: Double) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(level)
    }
}

@MainActor
private final class SpyRecordingCue: RecordingCuePresenting {
    private(set) var states: [RecordingCueState] = []
    private(set) var levels: [Double] = []
    private(set) var transcripts: [String] = []

    func apply(_ state: RecordingCueState) {
        guard state != states.last else { return }
        // Idle housekeeping before a run starts re-applies .hidden; only the
        // states from the first visible one onward are interesting.
        if states.isEmpty, state == .hidden { return }
        states.append(state)
    }

    func updateLevel(_ level: Double) {
        levels.append(level)
    }

    func updateTranscript(_ text: String) {
        transcripts.append(text)
    }

    private(set) var prewarmCount = 0
    func prewarm() {
        prewarmCount += 1
    }
}

@MainActor
private func makeCueState(
    recordingCue: SpyRecordingCue,
    transcriber: any Transcriber = FakeTranscriber(.success("bom dia, tudo bem?")),
    history: HistoryStore = HistoryStore(),
    settings: AppSettings? = nil
) -> AppState {
    AppState.fixture(
        settings: settings ?? makeCueTestSettings(),
        history: history,
        audioRecorder: FakeRecorder(),
        transcriber: transcriber,
        transformer: FakeTextTransformer(.success("Good morning, how are you?")),
        pasteboard: SpyPasteboard(),
        feedback: SpyFeedback(),
        autoPaster: SpyAutoPaster(),
        errorResetDelayNanoseconds: 0,
        feedbackFlashDurationNanoseconds: 0,
        recordingClock: FastForwardClock(),
        selectionReader: FakeSelectionReader(.empty),
        recordingCue: recordingCue
    )
}

@MainActor
private func makeCueTestSettings() -> AppSettings {
    let suiteName = testDomainName("SyrupRecordingCueTests")
    guard let userDefaults = TestDefaults(suiteName: suiteName) else {
        preconditionFailure("Unable to create isolated recording-cue test defaults")
    }
    userDefaults.removePersistentDomain(forName: suiteName)
    return AppSettings(
        userDefaults: userDefaults,
        defaultMicrophoneIDProvider: { "" }
    )
}

@MainActor
private func waitFor(
    _ condition: () -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    await eventually(sourceLocation: sourceLocation, condition)
    #expect(condition(), sourceLocation: sourceLocation)
}
