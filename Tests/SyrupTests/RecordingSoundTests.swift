import AVFoundation
import Foundation
import Testing
@testable import Syrup

@MainActor
struct RecordingSoundTests {
    @Test
    func toggleModePlaysStartStopAndCompletionSoundsInOrderAtConfiguredVolume() async {
        let settings = makeSoundSettings()
        settings.hotkeyMode = .toggle
        settings.playStartSound = true
        settings.playStopSound = true
        settings.playSounds = true
        settings.soundVolume = 0.65

        let recorder = LevelRecorder()
        let clock = ManualRecordingClock()
        let feedback = SpyFeedback()
        var stopSoundSnapshot: (state: PipelineState, finishCount: Int)?
        let state = makeSoundState(
            settings: settings,
            recorder: recorder,
            feedback: feedback,
            clock: clock
        )
        feedback.onSound = { sound in
            if sound == .recordingStopped {
                stopSoundSnapshot = (state.pipelineState, recorder.finishCount)
            }
        }

        // Toggle mode plays the start cue immediately after recorder.start() with no 300 ms wait.
        state.triggerPressed()
        let started = await eventually { feedback.sounds.count == 1 }
        #expect(started)
        #expect(clock.elapsed == .zero)
        #expect(feedback.sounds.first?.sound == .recordingStarted)
        #expect(feedback.sounds.first?.volume == 0.65)

        // Toggle stop finishes recorder, plays stop cue while still in .recording, then enters .transcribing.
        recorder.yield(dBFS: -60)
        await eventually { state.activeRun?.lastBufferWasQuiet == true }
        state.triggerPressed()
        let completed = await eventually { state.pipelineState == .idle && feedback.sounds.count == 3 }
        #expect(completed)

        #expect(stopSoundSnapshot?.state == .recording)
        #expect(stopSoundSnapshot?.finishCount == 1)
        #expect(feedback.sounds.map(\.sound) == [.recordingStarted, .recordingStopped, .success(.chime)])
        #expect(feedback.sounds.map(\.volume) == [0.65, 0.65, 0.65])
    }

    @Test
    func completionMuteDoesNotMuteStartOrStopCues() async {
        let settings = makeSoundSettings()
        settings.hotkeyMode = .toggle
        settings.playStartSound = true
        settings.playStopSound = true
        settings.playSounds = false
        settings.soundVolume = 0.8

        let recorder = LevelRecorder()
        let feedback = SpyFeedback()
        let state = makeSoundState(
            settings: settings,
            recorder: recorder,
            feedback: feedback,
            clock: ManualRecordingClock()
        )

        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        recorder.yield(dBFS: -60)
        await eventually { state.activeRun?.lastBufferWasQuiet == true }
        state.triggerPressed()
        await eventually { state.pipelineState == .idle }

        #expect(feedback.sounds.map(\.sound) == [.recordingStarted, .recordingStopped])
        #expect(feedback.successSoundCount == 0)
    }

    @Test
    func zeroVolumeSilencesStartStopAndCompletionSounds() async {
        let settings = makeSoundSettings()
        settings.hotkeyMode = .toggle
        settings.playStartSound = true
        settings.playStopSound = true
        settings.playSounds = true
        settings.soundVolume = 0.0

        let recorder = LevelRecorder()
        let feedback = SpyFeedback()
        let state = makeSoundState(
            settings: settings,
            recorder: recorder,
            feedback: feedback,
            clock: ManualRecordingClock()
        )

        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        recorder.yield(dBFS: -60)
        await eventually { state.activeRun?.lastBufferWasQuiet == true }
        state.triggerPressed()
        await eventually { state.pipelineState == .idle }

        #expect(feedback.sounds.isEmpty)
    }

    @Test
    func holdModeDelaysStartCueUntilMinimumHoldAndReReadsLiveSettings() async {
        let settings = makeSoundSettings()
        settings.hotkeyMode = .hold
        settings.playStartSound = true
        settings.playStopSound = true
        settings.soundVolume = 0.7

        let recorder = LevelRecorder()
        let clock = ManualRecordingClock()
        let feedback = SpyFeedback()
        let state = makeSoundState(
            settings: settings,
            recorder: recorder,
            feedback: feedback,
            clock: clock
        )

        state.triggerPressed()
        await eventually { recorder.startCount == 1 && clock.pendingSleeperCount == 1 }
        #expect(feedback.sounds.isEmpty)

        // Still silent at 299 ms.
        clock.advance(by: .milliseconds(299))
        for _ in 0..<5 { await Task.yield() }
        #expect(feedback.sounds.isEmpty)

        // Live volume adjustment before 300 ms takes effect when the start cue fires.
        settings.soundVolume = 0.4
        clock.advance(by: .milliseconds(1))
        let playedStart = await eventually { feedback.sounds.count == 1 }
        #expect(playedStart)
        #expect(feedback.sounds[0].sound == .recordingStarted)
        #expect(feedback.sounds[0].volume == 0.4)

        recorder.yield(dBFS: -60)
        await eventually { state.activeRun?.lastBufferWasQuiet == true }
        state.triggerReleased()
        let done = await eventually { state.pipelineState == .idle && feedback.sounds.count == 3 }
        #expect(done)
        #expect(feedback.sounds.map(\.sound) == [.recordingStarted, .recordingStopped, .success(.chime)])
        #expect(feedback.sounds.map(\.volume) == [0.4, 0.4, 0.4])
    }

    @Test
    func holdModeShortTapStaysSilentAndCancelsStartSoundSleeper() async {
        let settings = makeSoundSettings()
        settings.hotkeyMode = .hold
        settings.playStartSound = true
        settings.playStopSound = true
        settings.playSounds = true

        let recorder = LevelRecorder()
        let clock = ManualRecordingClock()
        let feedback = SpyFeedback()
        let state = makeSoundState(
            settings: settings,
            recorder: recorder,
            feedback: feedback,
            clock: clock
        )

        state.triggerPressed()
        await eventually { recorder.startCount == 1 && clock.pendingSleeperCount == 1 }

        clock.advance(by: .milliseconds(200))
        state.triggerReleased()
        #expect(state.pipelineState == .idle)

        let cancelled = await eventually { clock.cancelledSleeperCount == 1 }
        #expect(cancelled)

        clock.advance(by: .milliseconds(200))
        if state.pipelineState != .idle { state.cancelRequested() }
        await state.waitForPendingWork()
        #expect(feedback.sounds.isEmpty)
    }

    @Test
    func holdModeMenuStopBeforeMinimumHoldCancelsStartSoundTaskImmediately() async {
        let settings = makeSoundSettings()
        settings.hotkeyMode = .hold
        settings.playStartSound = true
        settings.playStopSound = false

        let history = HistoryStore()
        history.append(DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "old",
            output: "Previous",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success
        ))
        let recorder = LevelRecorder()
        let clock = ManualRecordingClock()
        let feedback = SpyFeedback()
        let state = makeSoundState(
            settings: settings,
            history: history,
            recorder: recorder,
            transcriber: FakeTranscriber(.suspended),
            feedback: feedback,
            clock: clock
        )

        state.startRevision()
        await eventually { recorder.startCount == 1 && clock.pendingSleeperCount == 1 }

        // Stop via menu at 50 ms: enters .transcribing without clearing the run yet;
        // requestStopRecording must cancel the start-sound sleeper immediately.
        clock.advance(by: .milliseconds(50))
        state.performRevisionMenuAction()
        let reachedTranscribing = await eventually { state.pipelineState == .transcribing }
        #expect(reachedTranscribing)
        let cancelled = await eventually { clock.cancelledSleeperCount == 1 }
        #expect(cancelled)

        clock.advance(by: .milliseconds(400))
        for _ in 0..<5 { await Task.yield() }
        #expect(feedback.sounds.isEmpty)

        state.cancelRequested()
        await state.waitForPendingWork()
    }

    @Test
    func stopSoundDoesNotPlayOnCancelFailureOrQuit() async throws {
        // 1. Cancel during recording
        do {
            let settings = makeSoundSettings()
            settings.hotkeyMode = .toggle
            settings.playStartSound = false
            settings.playStopSound = true
            let recorder = LevelRecorder()
            let feedback = SpyFeedback()
            let state = makeSoundState(settings: settings, recorder: recorder, feedback: feedback, clock: ManualRecordingClock())

            state.triggerPressed()
            await eventually { recorder.startCount == 1 }
            state.cancelRequested()
            await state.waitForPendingWork()
            #expect(feedback.sounds.isEmpty)
        }

        // 2. Recorder finish throws
        do {
            let settings = makeSoundSettings()
            settings.hotkeyMode = .toggle
            settings.playStopSound = true
            let recorder = ThrowingFinishRecorder()
            let clock = ManualRecordingClock()
            let feedback = SpyFeedback()
            let state = makeSoundState(settings: settings, recorder: recorder, feedback: feedback, clock: clock)

            state.triggerPressed()
            await eventually { recorder.startCount == 1 }
            state.triggerPressed()
            clock.advance(by: ReleaseTail.deadline)
            await eventually { state.pipelineState.isError }
            #expect(feedback.sounds.isEmpty)
        }

        // 3. Recording failure arrives during audioRecorder.finish()
        do {
            let settings = makeSoundSettings()
            settings.hotkeyMode = .toggle
            settings.playStopSound = true
            let recorder = GatedFinishRecorder()
            defer { recorder.completeFinish() }
            let clock = ManualRecordingClock()
            let feedback = SpyFeedback()
            let state = makeSoundState(settings: settings, recorder: recorder, feedback: feedback, clock: clock)

            state.triggerPressed()
            await eventually(timeout: .seconds(1)) { recorder.startCount == 1 }
            let runID = try #require(state.activeRunID)
            state.triggerPressed()
            clock.advance(by: ReleaseTail.deadline)
            await eventually(timeout: .seconds(1)) { recorder.isFinishing }
            state.recordingFailed(AudioRecordingError.audioBufferOverflow, runID: runID)
            recorder.completeFinish()
            await eventually(timeout: .seconds(1)) { state.pipelineState.isError }
            #expect(feedback.sounds.isEmpty)
        }

        // 4. Quit while recording
        do {
            let settings = makeSoundSettings()
            settings.hotkeyMode = .toggle
            settings.playStopSound = true
            let recorder = LevelRecorder()
            let feedback = SpyFeedback()
            let state = makeSoundState(settings: settings, recorder: recorder, feedback: feedback, clock: ManualRecordingClock())

            state.triggerPressed()
            await eventually { recorder.startCount == 1 }
            await state.prepareForTermination()
            #expect(feedback.sounds.isEmpty)
        }
    }

    @Test
    func previewSoundPlaysWhenIdleSkipsWhenRecordingOrZeroVolumeAndLeavesNoFlashOrHistory() async {
        let settings = makeSoundSettings()
        settings.soundVolume = 0.55
        let recorder = LevelRecorder()
        let feedback = SpyFeedback()
        let history = HistoryStore()
        let state = makeSoundState(settings: settings, history: history, recorder: recorder, feedback: feedback, clock: ManualRecordingClock())

        state.previewSound(.recordingStarted)
        #expect(feedback.sounds.count == 1)
        #expect(feedback.sounds[0].sound == .recordingStarted)
        #expect(feedback.sounds[0].volume == 0.55)
        #expect(state.status.isShowingSuccess == false)
        #expect(history.records.isEmpty)

        // Volume 0 skips preview.
        settings.soundVolume = 0.0
        state.previewSound(.recordingStopped)
        #expect(feedback.sounds.count == 1)

        // Recording skips preview even with non-zero volume.
        settings.soundVolume = 0.9
        state.triggerPressed()
        await eventually { recorder.startCount == 1 }
        #expect(state.pipelineState == .recording)
        state.previewSound(.success(.ping))
        #expect(feedback.sounds.count == 1)

        state.cancelRequested()
        await state.waitForPendingWork()
    }

    @Test
    func hybridAndPreQualifiedModifierHoldPlayStartCueImmediatelyWithoutSecondSoundOnLatch() async {
        // 1. Hybrid plays start cue immediately after recorder.start() and never plays a second sound on latch.
        do {
            let settings = makeSoundSettings()
            settings.hotkeyMode = .hybrid
            settings.playStartSound = true
            settings.playStopSound = true
            settings.soundVolume = 0.7

            let recorder = LevelRecorder()
            let clock = ManualRecordingClock()
            let feedback = SpyFeedback()
            let state = makeSoundState(settings: settings, recorder: recorder, feedback: feedback, clock: clock)

            state.triggerPressed()
            let started = await eventually { feedback.sounds.count == 1 }
            #expect(started)
            #expect(clock.elapsed == .zero)
            #expect(feedback.sounds.map(\.sound) == [.recordingStarted])

            clock.advance(by: .milliseconds(100))
            state.triggerReleased()
            #expect(state.isHybridRecordingLatched == true)
            #expect(feedback.sounds.count == 1)

            recorder.yield(dBFS: -60)
            await eventually { state.activeRun?.lastBufferWasQuiet == true }
            state.triggerPressed()
            let done = await eventually { state.pipelineState == .idle && feedback.sounds.count == 3 }
            #expect(done)
            #expect(feedback.sounds.map(\.sound) == [.recordingStarted, .recordingStopped, .success(.chime)])
        }

        // 2. Pre-qualified modifier hold in .hold mode also plays start cue immediately.
        do {
            let settings = makeSoundSettings()
            settings.hotkeyMode = .hold
            settings.playStartSound = true
            settings.playStopSound = false
            settings.soundVolume = 0.5

            let recorder = LevelRecorder()
            let clock = ManualRecordingClock()
            let feedback = SpyFeedback()
            let state = makeSoundState(settings: settings, recorder: recorder, feedback: feedback, clock: clock)

            state.triggerPressed(runMode: .hold, preQualifiedModifierHold: true)
            let started = await eventually { feedback.sounds.count == 1 }
            #expect(started)
            #expect(clock.elapsed == .zero)
            #expect(feedback.sounds[0].sound == .recordingStarted)

            state.cancelRequested()
            await state.waitForPendingWork()
        }
    }
}

@MainActor
private func makeSoundSettings() -> AppSettings {
    let suite = testDomainName("RecordingSoundTests")
    let defaults = TestDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
}

@MainActor
private func makeSoundState(
    settings: AppSettings,
    history: HistoryStore = HistoryStore(),
    recorder: any AudioRecording,
    transcriber: any Transcriber = FakeTranscriber(.success("hello")),
    feedback: SpyFeedback,
    clock: ManualRecordingClock
) -> AppState {
    AppState.fixture(
        settings: settings,
        history: history,
        audioRecorder: recorder,
        transcriber: transcriber,
        transformer: FakeTextTransformer(.success("Hello")),
        pasteboard: SpyPasteboard(),
        feedback: feedback,
        autoPaster: SpyAutoPaster(),
        errorResetDelayNanoseconds: 0,
        feedbackFlashDurationNanoseconds: 0,
        maximumRecordingDurationNanoseconds: 0,
        recordingClock: clock
    )
}

@MainActor
private final class ThrowingFinishRecorder: AudioRecording {
    private(set) var startCount = 0
    private var continuation: AudioBufferSequence.Continuation?

    func start() async throws -> AudioBufferSequence {
        startCount += 1
        let (stream, continuation) = AudioBufferSequence.makeStream()
        self.continuation = continuation
        return stream
    }

    func stop() {
        continuation?.finish()
        continuation = nil
    }

    func finish() async throws {
        continuation?.finish()
        continuation = nil
        throw AudioRecordingError.audioBufferOverflow
    }
}

@MainActor
private final class GatedFinishRecorder: AudioRecording {
    private(set) var startCount = 0
    private var continuation: AudioBufferSequence.Continuation?
    private var finishContinuation: CheckedContinuation<Void, Never>?
    var isFinishing: Bool { finishContinuation != nil }

    func start() async throws -> AudioBufferSequence {
        startCount += 1
        let (stream, continuation) = AudioBufferSequence.makeStream()
        self.continuation = continuation
        return stream
    }

    func stop() {
        continuation?.finish()
        continuation = nil
    }

    func finish() async throws {
        await withCheckedContinuation { continuation in
            finishContinuation = continuation
        }
        self.continuation?.finish()
        self.continuation = nil
    }

    func completeFinish() {
        let waiter = finishContinuation
        finishContinuation = nil
        waiter?.resume()
    }
}
