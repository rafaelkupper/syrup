import AVFoundation
import Foundation
import KeyboardShortcuts
import Synchronization
import Testing
@testable import Syrup

/// Pausing and resuming shortcuts.
@MainActor
struct HotkeyPauseTests {
    @Test func pauseUnregistersShortcutsAndResumeUsesCurrentWorkflows() {
        let suite = testDomainName("SyrupHotkeyCorrection")
        let defaults = TestDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let state = AppState.fixture(settings: settings, audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("fixture")), transformer: FakeTextTransformer(.success("fixture")),
            pasteboard: SpyPasteboard(), feedback: SpyFeedback(), autoPaster: SpyAutoPaster())
        let registration = CorrectionHotkeyRegistration()
        let controller = HotkeyController(appState: state, registration: registration)
        let removed = UUID()
        let added = UUID()
        controller.rebuildWorkflowShortcuts(workflowIDs: [removed])
        controller.setCancelShortcutEnabled(true)
        let enableCount = registration.enableCount
        controller.rebuildWorkflowShortcuts(workflowIDs: [removed])
        #expect(registration.enableCount == enableCount)
        controller.setListening(false)
        #expect(registration.enabled.isEmpty)
        controller.rebuildWorkflowShortcuts(workflowIDs: [added])
        #expect(registration.enabled.isEmpty)
        controller.setCancelShortcutEnabled(false)
        controller.setListening(true)
        #expect(registration.enabled == [.dictate, .dictateAndSend, .revise, .pasteLast, .switchWorkflow, .dictateWorkflow(added)])
        #expect(!registration.enabled.contains(.dictateWorkflow(removed)))
    }

    @Test func appPauseKeepsEditedWorkflowShortcutsDetached() {
        let suite = testDomainName("SyrupPauseCorrection")
        let defaults = TestDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let state = AppState.fixture(settings: settings,
            transcriberAssetManager: TranscriberAssetManager(prepare: { _ in .installed("fixture") }),
            audioRecorder: FakeRecorder(), transcriber: FakeTranscriber(.success("fixture")),
            transformer: FakeTextTransformer(.success("fixture")), pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(), autoPaster: SpyAutoPaster())
        let registration = CorrectionHotkeyRegistration()
        state.installHotkeys(registration: registration)
        #expect(registration.enabled.contains(.dictate))
        state.isHotkeyPaused = true
        let newID = settings.addWorkflow(from: WorkflowTemplate.templates()[0])
        registration.enabled.insert(.dictate)
        registration.enabled.insert(.dictateWorkflow(newID))
        state.refreshWorkflowHotkeys()
        #expect(registration.enabled.isEmpty)
        state.isHotkeyPaused = false
        #expect(registration.enabled.contains(.dictateWorkflow(newID)))
        #expect(!registration.enabled.contains(.cancelDictation))
    }

    /// Revise, Retry, and Run again work while shortcuts are paused. Only starting to pause ends a run.
    @Test(arguments: PausedRun.allCases)
    func anotherPauseReasonComingOrGoingLeavesARunAlone(kind: PausedRun) async {
        let transformer = FakeTextTransformer(.suspended)
        let pasteboard = SpyPasteboard()
        let history = HistoryStore()
        let record = kind.record
        history.append(record)
        let state = makeState(transformer: transformer, pasteboard: pasteboard, history: history)
        let registration = RegistrationSpy()
        state.installHotkeys(registration: registration)
        state.setHotkeysPaused(true, reason: .manual)
        state.setHotkeysPaused(true, reason: .focus)

        kind.start(state, record: record)
        let runID = state.activeRun?.id
        #expect(runID != nil)
        if kind == .revision { state.performRevisionMenuAction() }
        await eventually { await transformer.callCount == 1 }

        // A Focus ends, a link pauses and resumes, and the Focus returns, all while the user's own pause stays.
        state.setHotkeysPaused(false, reason: .focus)
        state.setHotkeysPaused(true, reason: .link)
        state.setHotkeysPaused(false, reason: .link)
        state.setHotkeysPaused(true, reason: .focus)
        #expect(state.activeRun?.id == runID)
        #expect(registration.enabled.isDisjoint(with: [.dictate, .dictateAndSend, .revise]))

        // Resuming shortcuts is no reason to stop it either.
        state.setHotkeysPaused(false, reason: .focus)
        state.setHotkeysPaused(false, reason: .manual)
        #expect(state.activeRun?.id == runID)
        #expect(registration.enabled.isSuperset(of: [.dictate, .dictateAndSend, .revise]))

        await transformer.succeed("New result")
        await settleRun(state)
        #expect(pasteboard.writes == ["New result"])
        #expect(await transformer.cancellationCount == 0)
    }

    @Test(arguments: [PauseReason.manual, .focus, .link])
    func startingToPauseEndsARun(reason: PauseReason) async {
        let pasteboard = SpyPasteboard()
        let state = makeState(transcriber: FakeTranscriber(.suspended), pasteboard: pasteboard)
        state.triggerPressed()
        #expect(state.pipelineState == .recording)
        state.setHotkeysPaused(true, reason: reason)
        #expect(state.activeRun == nil)
        #expect(state.pipelineState == .idle)
        await state.waitForPendingWork()
        #expect(pasteboard.writes.isEmpty)
    }

    @Test func reorderingWorkflowsKeepsEnabledShortcutsAndEnableCountUnchanged() {
        let suite = testDomainName("SyrupHotkeyReorder")
        let defaults = TestDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let a = Workflow(id: UUID(), name: "A", kind: .custom(instruction: "A", enforceOutputContract: true),
                         dictationLocaleID: "en-US", translationProvider: nil)
        let b = Workflow(id: UUID(), name: "B", kind: .custom(instruction: "B", enforceOutputContract: true),
                         dictationLocaleID: "en-US", translationProvider: nil)
        let c = Workflow(id: UUID(), name: "C", kind: .custom(instruction: "C", enforceOutputContract: true),
                         dictationLocaleID: "en-US", translationProvider: nil)
        settings.workflowList = WorkflowList(workflows: [a, b, c], activeWorkflowID: b.id)

        let state = AppState.fixture(
            settings: settings,
            transcriberAssetManager: TranscriberAssetManager(prepare: { _ in .installed("en-US") }),
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("fixture")),
            transformer: FakeTextTransformer(.success("fixture")),
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster()
        )
        let registration = CorrectionHotkeyRegistration()
        let controller = HotkeyController(appState: state, registration: registration)
        controller.rebuildWorkflowShortcuts(workflowIDs: settings.workflowList.workflows.map(\.id))

        let enabledBefore = registration.enabled
        let enableCountBefore = registration.enableCount
        #expect(enabledBefore == [
            .dictate, .dictateAndSend, .revise, .pasteLast, .switchWorkflow,
            .dictateWorkflow(a.id), .dictateWorkflow(b.id), .dictateWorkflow(c.id),
        ])

        settings.moveWorkflows(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(settings.workflowList.workflows.map(\.id) == [c.id, a.id, b.id])
        controller.rebuildWorkflowShortcuts(workflowIDs: settings.workflowList.workflows.map(\.id))

        #expect(registration.enabled == enabledBefore)
        #expect(registration.enableCount == enableCountBefore)
    }

    @Test func configurationImportRefreshRebuildsWorkflowShortcutsAndFnStateEvenWhenWorkflowListIsUnchanged() async throws {
        let suite = testDomainName("SyrupHotkeyConfigImport")
        let defaults = try #require(TestDefaults(suiteName: suite))
        let secretDir = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("SyrupHotkeyConfigImportSecrets"), directoryHint: .isDirectory)
        let keychain = KeychainStore(service: "org.syrup.SyrupTests", storageDirectory: secretDir)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: secretDir)
        }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let originalWorkflow = settings.activeWorkflow
        let preparedLocales = Mutex<[String]>([])
        let state = AppState.fixture(
            settings: settings,
            transcriberAssetManager: TranscriberAssetManager(prepare: { localeID in
                preparedLocales.withLock { $0.append(localeID) }
                return .installed(localeID)
            }),
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.success("fixture")),
            transformer: FakeTextTransformer(.success("fixture")),
            pasteboard: SpyPasteboard(),
            feedback: SpyFeedback(),
            autoPaster: SpyAutoPaster()
        )
        let registration = CorrectionHotkeyRegistration()
        let fnMonitor = FnKeyMonitor(sample: {
            FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 0)
        })
        defer { fnMonitor.stop() }
        let controller = HotkeyController(appState: state, registration: registration, fnKeyMonitor: fnMonitor)
        state.install(controller)

        #expect(registration.enabled.contains(.dictateWorkflow(originalWorkflow.id)))
        #expect(fnMonitor.isRunning == false)

        // 1. Equal-workflowList import that toggles dictateWithFnKey requires unconditional refreshWorkflowHotkeys().
        var sameListConfig = try settings.portableConfiguration()
        var prefs = sameListConfig.preferences
        prefs.dictateWithFnKey = true
        sameListConfig = PortableConfiguration(
            workflowList: sameListConfig.workflowList,
            glossaryList: sameListConfig.glossaryList,
            replacementList: sameListConfig.replacementList,
            providerProfiles: sameListConfig.providerProfiles,
            preferences: prefs
        )
        _ = try settings.applyConfiguration(sameListConfig, keychainStore: keychain)
        state.refreshWorkflowHotkeys()
        #expect(fnMonitor.isRunning)

        // 2. Different-workflowList import replaces shortcuts and prepares the new active locale.
        let importedWorkflow = Workflow(
            id: UUID(),
            name: "Imported",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        prefs.dictateWithFnKey = false
        let replacedConfig = PortableConfiguration(
            workflowList: WorkflowList(workflows: [importedWorkflow]),
            glossaryList: GlossaryList(),
            replacementList: ReplacementList(),
            providerProfiles: ProviderProfileList(),
            preferences: prefs
        )
        preparedLocales.withLock { $0.removeAll() }
        _ = try settings.applyConfiguration(replacedConfig, keychainStore: keychain)
        state.refreshWorkflowHotkeys()

        #expect(fnMonitor.isRunning == false)
        #expect(registration.enabled.contains(.dictateWorkflow(importedWorkflow.id)))
        #expect(registration.enabled.contains(.dictateWorkflow(originalWorkflow.id)) == false)
        #expect(await eventually { preparedLocales.withLock { $0.contains("en-US") } })
    }
}

/// The runs that can start while shortcuts are paused.
enum PausedRun: CaseIterable {
    case revision, retry, runAgain

    /// What it starts from. Only a failed result can be retried, and the others need one that worked.
    var record: DictationRecord {
        guard self == .retry else { return successfulRecord(output: "Earlier result") }
        return DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "Original dictation", output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Fixture failure"), provider: .openAICompatible
        )
    }

    @MainActor func start(_ state: AppState, record: DictationRecord) {
        switch self {
        case .revision: state.performRevisionMenuAction()
        case .retry: state.retryTranslation(recordID: record.id)
        case .runAgain: state.runAgain(recordID: record.id, workflowID: state.settings.activeWorkflow.id)
        }
    }
}

@MainActor private final class CorrectionHotkeyRegistration: HotkeyRegistering {
    var enabled: Set<KeyboardShortcuts.Name> = []
    var enableCount = 0
    func onKeyDown(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {}
    func onKeyUp(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {}
    func enable(_ name: KeyboardShortcuts.Name) { enabled.insert(name); enableCount += 1 }
    func disable(_ name: KeyboardShortcuts.Name) { enabled.remove(name) }
}
