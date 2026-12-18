import Foundation
import KeyboardShortcuts
import Synchronization
import Testing
@testable import Syrup

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SpeechModelIdleUnloadTests {
    @Test func idleUnloadTriggersAtExactBoundaryKeepsDiskFilesAndSkipsDiskCheck() async throws {
        let clock = ManualRecordingClock()
        let fixture = try IdleFixture(clock: clock)
        defer { fixture.clean() }

        #expect(fixture.manager.state == .downloaded)
        #expect(fixture.manager.unloadedWhileIdle == false)

        // Passive prepare loads a freshly discovered on-disk model.
        fixture.manager.prepareIfDownloaded()
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .ready)
        #expect(fixture.manager.unloadedWhileIdle == false)
        #expect(fixture.calls.values == ["load"])

        let diskChecksBeforeUnload = fixture.diskChecks.value

        // Just before the timeout, nothing unloads; passive no-op calls must not refresh idleSince.
        clock.advance(by: .seconds(299) + .milliseconds(999))
        fixture.manager.loadIfDownloaded()
        fixture.manager.prepareIfDownloaded()
        fixture.manager.unloadIfIdle(after: .seconds(300))
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .ready)
        #expect(fixture.calls.values == ["load"])

        // At exact timeout boundary (>= interval), the model unloads from memory only.
        clock.advance(by: .milliseconds(1))
        fixture.manager.unloadIfIdle(after: .seconds(300))
        #expect(fixture.manager.state == .downloaded)
        #expect(fixture.manager.unloadedWhileIdle == true)
        await fixture.manager.waitUntilIdle()

        #expect(fixture.manager.state == .downloaded)
        #expect(fixture.manager.unloadedWhileIdle == true)
        #expect(fixture.calls.values == ["load", "unload"])
        #expect(fixture.modelIsOnDisk == true)
        #expect(fixture.diskChecks.value == diskChecksBeforeUnload)

        // Passive prepare must not reload an idle-unloaded model.
        fixture.manager.prepareIfDownloaded()
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .downloaded)
        #expect(fixture.calls.values == ["load", "unload"])

        // Explicit demand reloads the model and clears unloadedWhileIdle.
        fixture.manager.loadIfDownloaded()
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .ready)
        #expect(fixture.manager.unloadedWhileIdle == false)
        #expect(fixture.calls.values == ["load", "unload", "load"])
    }

    @Test func removeClearsUnloadedWhileIdleFlagAndDeletesFiles() async throws {
        let clock = ManualRecordingClock()
        let fixture = try IdleFixture(clock: clock)
        defer { fixture.clean() }

        fixture.manager.loadIfDownloaded()
        await fixture.manager.waitUntilIdle()
        clock.advance(by: .seconds(300))
        fixture.manager.unloadIfIdle(after: .seconds(300))
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.unloadedWhileIdle == true)

        fixture.manager.remove()
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .notDownloaded)
        #expect(fixture.manager.unloadedWhileIdle == false)
        #expect(fixture.modelIsOnDisk == false)
    }

    @Test func activeUseReservationBlocksUnloadResetsIdleWindowOnReleaseAndIsIdempotent() async throws {
        let clock = ManualRecordingClock()
        let fixture = try IdleFixture(clock: clock)
        defer { fixture.clean() }

        fixture.manager.loadIfDownloaded()
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .ready)

        clock.advance(by: .seconds(240))
        let releaseFirst = fixture.manager.reserveUse()
        let releaseSecond = fixture.manager.reserveUse()

        // Past the original timeout while reserved: must stay loaded.
        clock.advance(by: .seconds(120))
        fixture.manager.unloadIfIdle(after: .seconds(300))
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .ready)

        // Releasing only the first token while the second is active must neither unload nor reset prematurely.
        releaseFirst()
        fixture.manager.unloadIfIdle(after: .seconds(300))
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .ready)

        // Releasing the last token while .ready resets idleSince to now (t = 420s).
        clock.advance(by: .seconds(60))
        releaseSecond()

        // 299 seconds after release: must still be loaded. Calling releaseSecond again is a no-op
        // and must NOT push idleSince forward.
        clock.advance(by: .seconds(299))
        releaseSecond()
        fixture.manager.unloadIfIdle(after: .seconds(300))
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .ready)

        // 1 second later (300 seconds after the first releaseSecond, only 1 second after duplicate call): unloads!
        clock.advance(by: .seconds(1))
        fixture.manager.unloadIfIdle(after: .seconds(300))
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .downloaded)
        #expect(fixture.manager.unloadedWhileIdle == true)
    }

    @Test func releasingReservationAfterRemovalDoesNotResurrectIdleTimer() async throws {
        let clock = ManualRecordingClock()
        let fixture = try IdleFixture(clock: clock)
        defer { fixture.clean() }

        fixture.manager.loadIfDownloaded()
        await fixture.manager.waitUntilIdle()
        let release = fixture.manager.reserveUse()
        fixture.manager.remove()
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .notDownloaded)

        release()
        clock.advance(by: .seconds(600))
        fixture.manager.unloadIfIdle(after: .seconds(300))
        await fixture.manager.waitUntilIdle()
        #expect(fixture.manager.state == .notDownloaded)
    }

    @Test func catalogUnloadIdleModelsUnloadsOnlyEligibleModels() async throws {
        let clock = ManualRecordingClock()
        let idleFixture = try IdleFixture(engine: .parakeetUltra, clock: clock)
        let activeFixture = try IdleFixture(engine: .parakeetRedux, clock: clock)
        defer {
            idleFixture.clean()
            activeFixture.clean()
        }

        idleFixture.manager.loadIfDownloaded()
        activeFixture.manager.loadIfDownloaded()
        await idleFixture.manager.waitUntilIdle()
        await activeFixture.manager.waitUntilIdle()

        let releaseActive = activeFixture.manager.reserveUse()
        defer { releaseActive() }

        clock.advance(by: .seconds(300))
        let catalog = SpeechModelCatalog(
            managers: [.parakeetUltra: idleFixture.manager, .parakeetRedux: activeFixture.manager],
            transcribers: [:]
        )
        catalog.unloadIdleModels(after: .seconds(300))
        await idleFixture.manager.waitUntilIdle()
        await activeFixture.manager.waitUntilIdle()

        #expect(idleFixture.manager.state == .downloaded)
        #expect(idleFixture.manager.unloadedWhileIdle == true)
        #expect(activeFixture.manager.state == .ready)
        #expect(activeFixture.manager.unloadedWhileIdle == false)
    }

    @Test func selectionTakeReleaseTransfersOwnershipOnce() {
        var releases = 0
        let selection = SpeechModelSelection(
            transcriber: nil,
            fallbackNotice: nil,
            release: { releases += 1 }
        )
        let first = selection.takeRelease()
        let second = selection.takeRelease()
        #expect(first != nil)
        #expect(second == nil)
        first?()
        #expect(releases == 1)
    }

    @Test func passiveRefreshSkipsIdleUnloadedModelsWhileOnDemandWarmReloadsAllBoundVoiceWorkflows() throws {
        let suite = testDomainName("SpeechReadinessIdle")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let activeVoice = Workflow(
            id: UUID(), name: "Active Voice", kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US", translationProvider: nil, input: .voice, speechEngine: .parakeetUltra
        )
        let routedVoice = Workflow(
            id: UUID(), name: "Routed Voice", kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US", translationProvider: nil, input: .voice, speechEngine: .parakeetRedux
        )
        let shortcutVoice = Workflow(
            id: UUID(), name: "Shortcut Voice", kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US", translationProvider: nil, input: .voice, speechEngine: .canaryFlash
        )
        let routedSelection = Workflow(
            id: UUID(), name: "Routed Selection", kind: .custom(instruction: "Summarize", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil, input: .selection, speechEngine: .nemotronStreaming
        )
        let unboundVoice = Workflow(
            id: UUID(), name: "Unbound Voice", kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US", translationProvider: nil, input: .voice, speechEngine: .parakeetUnifiedEN
        )
        KeyboardShortcuts.setShortcut(.init(.k, modifiers: [.command, .option, .shift]), for: .dictateWorkflow(shortcutVoice.id))
        defer { KeyboardShortcuts.setShortcut(nil, for: .dictateWorkflow(shortcutVoice.id)) }

        settings.workflowList = WorkflowList(
            workflows: [activeVoice, routedVoice, shortcutVoice, routedSelection, unboundVoice],
            activeWorkflowID: activeVoice.id,
            appRouting: [
                "com.example.routed": routedVoice.id,
                "com.example.selection": routedSelection.id,
            ]
        )

        let ultra = FakeParakeetModels(.downloaded, unloadedWhileIdle: true)
        let redux = FakeParakeetModels(.downloaded, unloadedWhileIdle: true)
        let canary = FakeParakeetModels(.downloaded, unloadedWhileIdle: true)
        let nemotron = FakeParakeetModels(.downloaded, unloadedWhileIdle: false)
        let unified = FakeParakeetModels(.downloaded, unloadedWhileIdle: false)

        let state = AppState.fixture(
            settings: settings,
            transcriberAssetManager: TranscriberAssetManager(prepare: { .installed($0) }),
            speechModels: [
                .parakeetUltra: InstalledSpeechModel(transcriber: FakeTranscriber(.success("x")), models: ultra),
                .parakeetRedux: InstalledSpeechModel(transcriber: FakeTranscriber(.success("x")), models: redux),
                .canaryFlash: InstalledSpeechModel(transcriber: FakeTranscriber(.success("x")), models: canary),
                .nemotronStreaming: InstalledSpeechModel(transcriber: FakeTranscriber(.success("x")), models: nemotron),
                .parakeetUnifiedEN: InstalledSpeechModel(transcriber: FakeTranscriber(.success("x")), models: unified),
            ]
        )

        // Passive prepare skips idle-unloaded bound models and ignores selection/unbound workflows.
        state.refreshWorkflowHotkeys()
        #expect(ultra.prepareRequests == 1)
        #expect(ultra.loadRequests == 0)
        #expect(redux.prepareRequests == 1)
        #expect(redux.loadRequests == 0)
        #expect(canary.prepareRequests == 1)
        #expect(canary.loadRequests == 0)
        #expect(nemotron.prepareRequests == 0)
        #expect(nemotron.loadRequests == 0)
        #expect(unified.prepareRequests == 0)
        #expect(unified.loadRequests == 0)

        // Explicit on-demand warm reloads active, app-routed, and shortcut-bound voice models even when idle-unloaded.
        state.warmBoundSpeechModelsOnDemand()
        #expect(ultra.loadRequests == 1)
        #expect(redux.loadRequests == 1)
        #expect(canary.loadRequests == 1)
        #expect(nemotron.loadRequests == 0)
        #expect(unified.loadRequests == 0)

        // Active selection workflow is never warmed on demand either.
        settings.setActiveWorkflowID(routedSelection.id)
        state.warmBoundSpeechModelsOnDemand()
        #expect(nemotron.loadRequests == 0)
        #expect(redux.loadRequests == 2)
        #expect(canary.loadRequests == 2)

        // Idle sweep forwards interval to all registered models.
        state.unloadIdleSpeechModels(after: .seconds(900))
        #expect(ultra.unloadIntervals == [.seconds(900)])
        #expect(redux.unloadIntervals == [.seconds(900)])
        #expect(canary.unloadIntervals == [.seconds(900)])
        #expect(nemotron.unloadIntervals == [.seconds(900)])
        #expect(unified.unloadIntervals == [.seconds(900)])
    }

    @Test func voiceRunReservesModelUntilDecoderReturnsEvenWhenCancelledMidDecode() async throws {
        let suite = testDomainName("VoiceRunReservation")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let clock = ManualRecordingClock()
        let modelFixture = try IdleFixture(engine: .parakeetUltra, clock: clock)
        defer { modelFixture.clean() }
        modelFixture.manager.loadIfDownloaded()
        await modelFixture.manager.waitUntilIdle()
        #expect(modelFixture.manager.state == .ready)

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(), name: "Dictate", kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US", translationProvider: nil, speechEngine: .parakeetUltra
        )])

        let decoder = CancellationIgnoringModelTranscriber()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.suspended),
            speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: decoder, models: modelFixture.manager)],
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock()
        )

        state.triggerPressed()
        await eventually { await decoder.started }
        state.triggerReleased()
        await eventually { state.pipelineState == .transcribing }

        // Even after advancing well past the idle timeout and cancelling the run while the decoder
        // is still running, the reservation must block unload until the decoder actually returns.
        clock.advance(by: .seconds(600))
        state.cancelRequested()
        await eventually { await decoder.wasCancelled }
        state.unloadIdleSpeechModels(after: .seconds(300))
        await modelFixture.manager.waitUntilIdle()
        #expect(modelFixture.manager.state == .ready)

        // Once the decoder finishes, releaseModel runs and resets idleSince to now.
        await decoder.finish()
        await state.waitForPendingWork()

        clock.advance(by: .seconds(299))
        state.unloadIdleSpeechModels(after: .seconds(300))
        await modelFixture.manager.waitUntilIdle()
        #expect(modelFixture.manager.state == .ready)

        clock.advance(by: .seconds(1))
        state.unloadIdleSpeechModels(after: .seconds(300))
        await modelFixture.manager.waitUntilIdle()
        #expect(modelFixture.manager.state == .downloaded)
        #expect(modelFixture.manager.unloadedWhileIdle == true)
    }

    @Test func earlyCancelBeforeTranscriptionReleasesUnclaimedReservation() async throws {
        let suite = testDomainName("EarlyCancelReservation")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let models = FakeParakeetModels(.ready)
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(), name: "Dictate", kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US", translationProvider: nil, speechEngine: .parakeetUltra
        )])

        let recorder = BlockingStartRecorder()
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: FakeTranscriber(.success("apple")),
            speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: FakeTranscriber(.success("model")), models: models)],
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock()
        )

        state.triggerPressed()
        await eventually { recorder.isWaiting }
        #expect(models.activeReservations == 1)

        state.cancelRequested()
        #expect(models.activeReservations == 0)
        recorder.failStart()
        await state.waitForPendingWork()
        #expect(models.activeReservations == 0)
    }

    @Test func dictatingWhileIdleUnloadedUsesAppleAndTriggersBackgroundReload() async throws {
        let suite = testDomainName("IdleUnloadedDictation")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let clock = ManualRecordingClock()
        let modelFixture = try IdleFixture(engine: .parakeetUltra, clock: clock)
        defer { modelFixture.clean() }
        modelFixture.manager.loadIfDownloaded()
        await modelFixture.manager.waitUntilIdle()
        clock.advance(by: .seconds(300))
        modelFixture.manager.unloadIfIdle(after: .seconds(300))
        await modelFixture.manager.waitUntilIdle()
        #expect(modelFixture.manager.state == .downloaded)
        #expect(modelFixture.manager.unloadedWhileIdle == true)

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.workflowList = WorkflowList(workflows: [Workflow(
            id: UUID(), name: "Dictate", kind: .transcribeOnly(cleanup: false),
            dictationLocaleID: "en-US", translationProvider: nil, speechEngine: .parakeetUltra
        )])
        let clipboard = SpyPasteboard()
        let feedback = SpyFeedback()
        let modelTranscriber = FakeTranscriber(.success("parakeet words"))
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("apple words")),
            speechModels: [.parakeetUltra: InstalledSpeechModel(transcriber: modelTranscriber, models: modelFixture.manager)],
            pasteboard: clipboard,
            feedback: feedback,
            maximumRecordingDurationNanoseconds: 0,
            recordingClock: FastForwardClock()
        )

        state.triggerPressed()
        await Task.yield()
        state.triggerReleased()
        await eventually { state.pipelineState == .idle }

        #expect(clipboard.writes == ["apple words"])
        #expect(await modelTranscriber.callCount == 0)
        #expect(feedback.errorMessages == ["Parakeet Ultra is still loading - this dictation used Apple speech recognition."])

        await modelFixture.manager.waitUntilIdle()
        #expect(modelFixture.manager.state == .ready)
        #expect(modelFixture.manager.unloadedWhileIdle == false)
    }
}

private final class AtomicInt: Sendable {
    private let storage = Mutex(0)
    var value: Int { storage.withLock { $0 } }
    func increment() { storage.withLock { $0 += 1 } }
}

@MainActor
private final class IdleFixture {
    let root: URL
    let manager: SpeechModelManager
    let calls = CallRecord()
    let diskChecks = AtomicInt()

    var modelIsOnDisk: Bool { RegressionFixture.isComplete(manager.directory) }

    init(engine: SpeechEngine = .parakeetUltra, clock: ManualRecordingClock) throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("SpeechModelIdle"), directoryHint: .isDirectory)
        self.root = root
        let directory = root.appending(path: engine.modelFolder ?? engine.rawValue, directoryHint: .isDirectory)
        try RegressionFixture.writeModel(at: directory)
        let calls = calls
        let diskChecks = diskChecks
        manager = SpeechModelManager(
            engine: engine,
            operations: .init(
                modelsExist: { dir in
                    diskChecks.increment()
                    return RegressionFixture.isComplete(dir)
                },
                download: { _, _ in },
                load: { dir in
                    calls.append("load")
                    guard RegressionFixture.isComplete(dir) else { throw CocoaError(.fileReadNoSuchFile) }
                },
                unload: {
                    calls.append("unload")
                }
            ),
            isSupported: true,
            storageDirectory: root,
            now: { clock.now }
        )
    }

    func clean() {
        try? FileManager.default.removeItem(at: root)
    }
}

private actor CancellationIgnoringModelTranscriber: Transcriber {
    private var continuation: CheckedContinuation<String, Never>?
    private var finished = false
    private(set) var started = false
    private(set) var wasCancelled = false

    func transcribe(_ audio: AudioBufferSequence, request: TranscriptionRequest) async throws -> String {
        started = true
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if finished { continuation.resume(returning: "late") } else { self.continuation = continuation }
            }
        } onCancel: {
            Task { await self.markCancelled() }
        }
    }

    func finish() {
        finished = true
        continuation?.resume(returning: "late")
        continuation = nil
    }

    private func markCancelled() { wasCancelled = true }
}

@MainActor
private final class BlockingStartRecorder: AudioRecording {
    var onFailure: (@MainActor (Error) -> Void)?
    private var continuation: CheckedContinuation<AudioBufferSequence, Error>?
    var isWaiting: Bool { continuation != nil }

    func start() async throws -> AudioBufferSequence {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func finish() async throws {}
    func stop() {}

    func failStart() {
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }
}
