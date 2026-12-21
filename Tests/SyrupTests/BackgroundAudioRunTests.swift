import Foundation
import Synchronization
import Testing
@testable import Syrup

@MainActor
struct BackgroundAudioRunTests {
    @Test func workflowOverrideMuteOverGlobalKeepPlayingMutesAndRestoresOnce() async throws {
        let suite = testDomainName("BackgroundAudioOverrideMute")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.backgroundAudioMode = .keepPlaying
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.backgroundAudio = .mute }

        let rig = OutputAudioRig()
        defer { rig.cleanUp() }
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Hello.")),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            outputDucker: rig.makeDucker()
        )

        state.triggerPressed()
        await eventually { rig.muteWrites == [[0: true]] }
        #expect(rig.volumeWrites.isEmpty)

        // Mutating both global setting and workflow override mid-run leaves the active run untouched and still restores once.
        settings.backgroundAudioMode = .keepPlaying
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.backgroundAudio = .keepPlaying }

        state.triggerReleased()
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(rig.muteWrites == [[0: true], [0: false]])
        #expect(rig.volumeWrites.isEmpty)
    }

    @Test func workflowOverrideKeepPlayingOverGlobalLowerTouchesNothingAndQueuesNoPendingWork() async throws {
        let suite = testDomainName("BackgroundAudioOverrideKeep")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.backgroundAudioMode = .lower
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.backgroundAudio = .keepPlaying }

        let rig = OutputAudioRig()
        defer { rig.cleanUp() }
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("hello")),
            transformer: FakeTextTransformer(.success("Hello.")),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            outputDucker: rig.makeDucker()
        )

        state.triggerPressed()
        await Task.yield()
        #expect(state.outputVolume.pending == nil)
        state.triggerReleased()
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(state.outputVolume.pending == nil)
        #expect(rig.volumeWrites.isEmpty)
        #expect(rig.muteWrites.isEmpty)
    }

    @Test func nilOverrideFollowsGlobalModeAndMuteRestoresOnCancelFailureAndQuit() async throws {
        let suite = testDomainName("BackgroundAudioMutePaths")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.backgroundAudioMode = .mute

        // 1. Cancel restores once.
        let cancelRig = OutputAudioRig()
        defer { cancelRig.cleanUp() }
        let cancelState = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.suspended),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            outputDucker: cancelRig.makeDucker()
        )
        cancelState.triggerPressed()
        await eventually { cancelRig.muteWrites == [[0: true]] }
        cancelState.cancelRequested()
        await cancelState.waitForPendingWork()
        #expect(cancelRig.muteWrites == [[0: true], [0: false]])

        // 2. Failure restores once.
        let failRig = OutputAudioRig()
        defer { failRig.cleanUp() }
        let failState = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.failure(.transcriber)),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            outputDucker: failRig.makeDucker()
        )
        failState.triggerPressed()
        await settleRun(failState)
        await failState.waitForPendingWork()
        #expect(failRig.muteWrites == [[0: true], [0: false]])

        // 3. Quit waits for mute restore.
        let quitRig = OutputAudioRig()
        defer { quitRig.cleanUp() }
        let quitState = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.suspended),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            outputDucker: quitRig.makeDucker()
        )
        quitState.triggerPressed()
        await eventually { quitRig.muteWrites == [[0: true]] }
        await quitState.prepareForTermination()
        #expect(quitRig.muteWrites == [[0: true], [0: false]])
    }

    @Test func revisionCarriesWorkflowBackgroundAudioOverride() async throws {
        let suite = testDomainName("BackgroundAudioRevision")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.backgroundAudioMode = .keepPlaying
        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.backgroundAudio = .mute }

        let history = HistoryStore()
        history.append(DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: "hello",
            output: "Hello.",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success,
            provider: .openAICompatible
        ))

        let rig = OutputAudioRig()
        defer { rig.cleanUp() }
        let state = AppState.fixture(
            settings: settings,
            history: history,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("shorter")),
            transformer: FakeTextTransformer(.success("Hi.")),
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock(),
            outputDucker: rig.makeDucker()
        )

        state.startRevision()
        await eventually { rig.muteWrites == [[0: true]] }
        state.revisionTriggerReleased()
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(rig.muteWrites == [[0: true], [0: false]])
    }

    @Test func selectionRetryAndReprocessNeverTouchSystemAudio() async throws {
        let suite = testDomainName("BackgroundAudioNonVoice")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.backgroundAudioMode = .mute
        let selectionWorkflow = Workflow(
            id: UUID(),
            name: "Selection",
            kind: .custom(instruction: "Summarize", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            input: .selection
        )
        let voiceWorkflow = Workflow(
            id: UUID(),
            name: "Voice",
            kind: .custom(instruction: "Polish", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            backgroundAudio: .mute
        )
        settings.workflowList = WorkflowList(workflows: [selectionWorkflow, voiceWorkflow], activeWorkflowID: selectionWorkflow.id)

        let history = HistoryStore()
        let failedRecordID = UUID()
        history.append(DictationRecord(
            id: failedRecordID,
            finishedAt: .now,
            transcript: "hello world",
            output: nil,
            transformation: .custom(workflowName: "Voice", instruction: "Polish"),
            outcome: .failed(message: "timeout"),
            provider: .openAICompatible
        ))

        let rig = OutputAudioRig()
        defer { rig.cleanUp() }
        let state = AppState.fixture(
            settings: settings,
            history: history,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("unused")),
            transformer: FakeTextTransformer(.success("Done.")),
            selectionReader: FakeSelectionReader(.text("Some selected text")),
            outputDucker: rig.makeDucker()
        )

        // Selection run.
        state.triggerPressed()
        await settleRun(state)
        await state.waitForPendingWork()
        #expect(state.outputVolume.pending == nil)

        // Retry run.
        state.retryTranslation(recordID: failedRecordID)
        await settleRun(state)
        await state.waitForPendingWork()
        #expect(state.outputVolume.pending == nil)

        // Reprocess run.
        state.runAgain(recordID: failedRecordID, workflowID: voiceWorkflow.id)
        await settleRun(state)
        await state.waitForPendingWork()
        #expect(state.outputVolume.pending == nil)

        #expect(rig.volumeWrites.isEmpty)
        #expect(rig.muteWrites.isEmpty)
    }

    @Test func backgroundAudioCopyAndWorkflowBindingsCoverAllModes() throws {
        #expect(BackgroundAudioCopy.caption(.keepPlaying) == "Other audio is left alone")
        #expect(BackgroundAudioCopy.caption(.lower) == "Turns the Mac down to 30%, then restores it")
        #expect(BackgroundAudioCopy.caption(.mute) == "Mutes the Mac, then restores it. Syrup's start sound is muted too.")
        #expect(BackgroundAudioCopy.defaultTitle(global: .keepPlaying) == "Default (Keep playing)")
        #expect(BackgroundAudioCopy.defaultTitle(global: .lower) == "Default (Lower)")
        #expect(BackgroundAudioCopy.defaultTitle(global: .mute) == "Default (Mute)")
        #expect(BackgroundAudioCopy.workflowCaption == "Only while this workflow records")

        let suite = testDomainName("BackgroundAudioBindings")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let assetManager = TranscriberAssetManager(prepare: { .installed($0) })
        let catalog = SpeechModelCatalog(managers: [:], transcribers: [:])
        let bindings = WorkflowBindings(
            settings: settings,
            workflowID: settings.activeWorkflow.id,
            assetManager: assetManager,
            speechModels: catalog
        )

        #expect(bindings.backgroundAudio.wrappedValue == nil)
        bindings.backgroundAudio.wrappedValue = .mute
        #expect(settings.activeWorkflow.backgroundAudio == .mute)
        bindings.backgroundAudio.wrappedValue = nil
        #expect(settings.activeWorkflow.backgroundAudio == nil)
    }
}

private final class OutputAudioRig: OutputVolumeControlling, OutputMuteControlling {
    struct State {
        var volume: [UInt32: Float32] = [0: 0.8]
        var mute: [UInt32: Bool] = [0: false]
        var volumeWrites: [[UInt32: Float32]] = []
        var muteWrites: [[UInt32: Bool]] = []
    }

    private let state = Mutex(State())
    private let suite = testDomainName("OutputAudioRig")

    var volumeWrites: [[UInt32: Float32]] { state.withLock { $0.volumeWrites } }
    var muteWrites: [[UInt32: Bool]] { state.withLock { $0.muteWrites } }

    func defaultOutputVolume() -> OutputVolume? {
        state.withLock { OutputVolume(deviceUID: "speakers", channels: $0.volume) }
    }
    func volume(for deviceUID: String) -> OutputVolume? { defaultOutputVolume() }
    func setVolume(_ volume: OutputVolume) {
        state.withLock {
            $0.volumeWrites.append(volume.channels)
            $0.volume.merge(volume.channels) { _, new in new }
        }
    }

    func defaultOutputMute() -> OutputMute? {
        state.withLock { OutputMute(deviceUID: "speakers", elements: $0.mute) }
    }
    func mute(for deviceUID: String) -> OutputMute? { defaultOutputMute() }
    func setMute(_ mute: OutputMute) {
        state.withLock {
            $0.muteWrites.append(mute.elements)
            $0.mute.merge(mute.elements) { _, new in new }
        }
    }

    func makeDucker() -> OutputDucker {
        OutputDucker(
            controller: self,
            muteController: self,
            userDefaults: TestDefaults(suiteName: suite)!
        )
    }

    func cleanUp() { TestDefaults.removeSuite(suite) }
}
