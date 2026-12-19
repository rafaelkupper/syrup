import Foundation
import KeyboardShortcuts
import Synchronization
import Testing
@testable import Syrup

@MainActor
final class FakeAutomationHost: AutomationHost {
    struct StartCall: Equatable {
        let workflowID: UUID?
        let holdsPaste: Bool
        let startedByDeepLink: Bool
    }

    struct PauseCall: Equatable {
        let paused: Bool
        let reason: PauseReason
    }

    struct TransformCall: Equatable {
        let text: String
        let workflowID: UUID
    }

    var snapshot: AutomationSnapshot
    var selectWorkflowResult = true
    var transformHandler: @MainActor (String, UUID) async throws -> String = { text, _ in "transformed:\(text)" }

    private(set) var selectedWorkflowIDs: [UUID] = []
    private(set) var startCalls: [StartCall] = []
    private(set) var stopCallCount = 0
    private(set) var cancelCallCount = 0
    private(set) var pauseCalls: [PauseCall] = []
    private(set) var transformCalls: [TransformCall] = []
    private(set) var openSettingsCallCount = 0

    init(snapshot: AutomationSnapshot) {
        self.snapshot = snapshot
    }

    static func makeWorkflow(
        id: UUID = UUID(),
        name: String = "Translate",
        input: AutomationWorkflowInput = .voice,
        readsSelection: Bool = false,
        isTranscribeOnly: Bool = false,
        isActive: Bool = true
    ) -> AutomationWorkflow {
        AutomationWorkflow(
            id: id,
            name: name,
            input: input,
            readsSelection: readsSelection,
            isTranscribeOnly: isTranscribeOnly,
            isActive: isActive
        )
    }

    static func makeSnapshot(
        phase: AutomationPhase = .idle,
        isPaused: Bool = false,
        pauseReasons: Set<PauseReason> = [],
        workflows: [AutomationWorkflow]? = nil,
        activeWorkflowID: UUID? = nil,
        isPastingLast: Bool = false,
        hasNewerWorkflowBlob: Bool = false,
        activeRunStartedByDeepLink: Bool = false,
        activeRunDeliveryCommitted: Bool = false,
        access: AutomationAccess = .none
    ) -> AutomationSnapshot {
        let list = workflows ?? [makeWorkflow()]
        let active = activeWorkflowID.flatMap { id in list.first { $0.id == id } } ?? list[0]
        return AutomationSnapshot(
            phase: phase,
            isPaused: isPaused || pauseReasons.isEmpty == false,
            pauseReasons: pauseReasons,
            activeWorkflowID: active.id,
            activeWorkflowName: active.name,
            workflows: list,
            isPastingLast: isPastingLast,
            hasNewerWorkflowBlob: hasNewerWorkflowBlob,
            activeRunStartedByDeepLink: activeRunStartedByDeepLink,
            activeRunDeliveryCommitted: activeRunDeliveryCommitted,
            access: access
        )
    }

    func automationSnapshot() -> AutomationSnapshot {
        snapshot
    }

    @discardableResult
    func automationSelectWorkflow(id: UUID) -> Bool {
        selectedWorkflowIDs.append(id)
        return selectWorkflowResult
    }

    func automationStartDictation(workflowID: UUID?, holdsPaste: Bool, startedByDeepLink: Bool) {
        startCalls.append(StartCall(
            workflowID: workflowID,
            holdsPaste: holdsPaste,
            startedByDeepLink: startedByDeepLink
        ))
    }

    func automationStopDictation() {
        stopCallCount += 1
    }

    func automationCancelDictation() {
        cancelCallCount += 1
    }

    func automationSetHotkeysPaused(_ paused: Bool, reason: PauseReason) {
        pauseCalls.append(PauseCall(paused: paused, reason: reason))
    }

    func automationTransform(text: String, workflowID: UUID) async throws -> String {
        transformCalls.append(TransformCall(text: text, workflowID: workflowID))
        return try await transformHandler(text, workflowID)
    }

    func automationOpenSettings() {
        openSettingsCallCount += 1
    }
}

@MainActor
struct AutomationCenterTests {
    // MARK: - Machine-local gates & K1 exclusion

    @Test func machineLocalAutomationSettingsDefaultOffUseStrictBoolAndFireChangeCallback() throws {
        let suite = testDomainName("AutomationSettings")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.allowDeepLinks == false)
        #expect(initial.allowDeepLinksToStartDictation == false)
        #expect(initial.allowCommandLine == false)
        #expect(initial.automationAccess == .none)
        // Zero write-back on init.
        #expect(defaults.object(forKey: "allowDeepLinks") == nil)
        #expect(defaults.object(forKey: "allowDeepLinksToStartDictation") == nil)
        #expect(defaults.object(forKey: "allowCommandLine") == nil)

        // Non-bool stored values must be rejected by storedStrictBool.
        defaults.set(1, forKey: "allowDeepLinks")
        defaults.set("true", forKey: "allowDeepLinksToStartDictation")
        defaults.set(1.0, forKey: "allowCommandLine")
        let nonBoolReload = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(nonBoolReload.allowDeepLinks == false)
        #expect(nonBoolReload.allowDeepLinksToStartDictation == false)
        #expect(nonBoolReload.allowCommandLine == false)

        var notifications = 0
        nonBoolReload.onAutomationAccessChanged = { notifications += 1 }
        nonBoolReload.allowDeepLinks = false
        nonBoolReload.allowDeepLinksToStartDictation = false
        nonBoolReload.allowCommandLine = false
        #expect(notifications == 0)

        // Tier 2 effective only when master deep-links switch is also enabled.
        nonBoolReload.allowDeepLinksToStartDictation = true
        #expect(notifications == 1)
        #expect(nonBoolReload.automationAccess == AutomationAccess(
            deepLinks: false,
            deepLinksStartDictation: false,
            commandLine: false
        ))

        nonBoolReload.allowDeepLinks = true
        #expect(notifications == 2)
        #expect(nonBoolReload.automationAccess == AutomationAccess(
            deepLinks: true,
            deepLinksStartDictation: true,
            commandLine: false
        ))

        nonBoolReload.allowCommandLine = true
        #expect(notifications == 3)
        #expect(nonBoolReload.automationAccess == AutomationAccess(
            deepLinks: true,
            deepLinksStartDictation: true,
            commandLine: true
        ))

        let reloaded = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(reloaded.allowDeepLinks)
        #expect(reloaded.allowDeepLinksToStartDictation)
        #expect(reloaded.allowCommandLine)
    }

    @Test func portableConfigurationExcludesAndPreservesMachineLocalAutomationSettings() throws {
        let sourceSuite = testDomainName("AutomationExportSource")
        let targetSuite = testDomainName("AutomationImportTarget")
        let sourceDefaults = try #require(TestDefaults(suiteName: sourceSuite))
        let targetDefaults = try #require(TestDefaults(suiteName: targetSuite))
        let secretDir = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("AutomationImportSecrets"), directoryHint: .isDirectory)
        let keychain = KeychainStore(service: "org.syrup.SyrupTests", storageDirectory: secretDir)
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
            try? FileManager.default.removeItem(at: secretDir)
        }

        let source = AppSettings(userDefaults: sourceDefaults, defaultMicrophoneIDProvider: { "" })
        source.allowDeepLinks = true
        source.allowDeepLinksToStartDictation = true
        source.allowCommandLine = true

        let exportedData = try source.exportConfigurationData()
        let exportedText = String(decoding: exportedData, as: UTF8.self)
        #expect(exportedText.contains("allowDeepLinks") == false)
        #expect(exportedText.contains("allowDeepLinksToStartDictation") == false)
        #expect(exportedText.contains("allowCommandLine") == false)

        let target = AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "" })
        target.allowDeepLinks = false
        target.allowDeepLinksToStartDictation = true
        target.allowCommandLine = false

        let decoded = try ConfigurationCodec.decode(exportedData)
        _ = try target.applyConfiguration(decoded, keychainStore: keychain)

        #expect(target.allowDeepLinks == false)
        #expect(target.allowDeepLinksToStartDictation == true)
        #expect(target.allowCommandLine == false)
    }

    // MARK: - PauseReason union in AppState

    @Test func pauseReasonsUnionPreservesOwnershipAcrossManualFocusAndLink() async throws {
        let suite = testDomainName("PauseReasonsUnion")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let state = AppState.fixture(settings: settings)
        let registration = PauseRegistrationSpy()
        state.installHotkeys(registration: registration)
        #expect(state.isHotkeyPaused == false)
        #expect(state.pauseReasons.isEmpty)
        #expect(registration.enabled.contains(.dictate))

        // Focus pause + manual pause: turning Focus off keeps manual pause active.
        state.setHotkeysPaused(true, reason: .manual)
        state.setHotkeysPaused(true, reason: .focus)
        #expect(state.isHotkeyPaused)
        #expect(state.pauseReasons == [.manual, .focus])
        #expect(registration.enabled.isEmpty)

        state.setHotkeysPaused(false, reason: .focus)
        #expect(state.isHotkeyPaused)
        #expect(state.pauseReasons == [.manual])
        #expect(registration.enabled.isEmpty)

        // Link resume cannot clear manual pause.
        state.setHotkeysPaused(false, reason: .link)
        #expect(state.isHotkeyPaused)
        #expect(state.pauseReasons == [.manual])

        // Manual resume clears both manual and link pauses so the user always retains override.
        state.setHotkeysPaused(true, reason: .link)
        #expect(state.pauseReasons == [.manual, .link])
        state.isHotkeyPaused = false
        #expect(state.isHotkeyPaused == false)
        #expect(state.pauseReasons.isEmpty)
        #expect(registration.enabled.contains(.dictate))

        // Focus off does not clear a link pause; link off does not clear a Focus pause.
        state.setHotkeysPaused(true, reason: .focus)
        state.setHotkeysPaused(true, reason: .link)
        state.setHotkeysPaused(false, reason: .link)
        #expect(state.pauseReasons == [.focus])
        #expect(state.isHotkeyPaused)

        state.setHotkeysPaused(true, reason: .link)
        state.setHotkeysPaused(false, reason: .focus)
        #expect(state.pauseReasons == [.link])
        #expect(state.isHotkeyPaused)

        // Manual resume while only .link is active still resumes cleanly.
        state.isHotkeyPaused = false
        #expect(state.isHotkeyPaused == false)
        #expect(state.pauseReasons.isEmpty)
    }

    // MARK: - Access gates & logging

    @Test func accessGatesEnforceSourcePermissionsAndLogContentFreeReasons() async throws {
        let host = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(access: .none))
        let events = Mutex<[AutomationLogEvent]>([])

        try await AutomationLog.$sink.withValue({ event in events.withLock { $0.append(event) } }) {
            // Intents bypass link/CLI toggles.
            let status = try await AutomationCenter.perform(.status, source: .intent, on: host)
            #expect(status == .status(host.snapshot))

            // CLI blocked when allowCommandLine == false.
            await #expect(throws: AutomationError.disabled) {
                try await AutomationCenter.perform(.status, source: .commandLine, on: host)
            }

            // Deep link Tier 1 blocked when allowDeepLinks == false.
            await #expect(throws: AutomationError.disabled) {
                try await AutomationCenter.perform(.openSettings, source: .deepLink, on: host)
            }
            #expect(events.withLock { $0 } == [.deepLinkDisabled])

            // Deep link Tier 1 allowed, Tier 2 blocked when deepLinksStartDictation == false.
            host.snapshot = FakeAutomationHost.makeSnapshot(
                access: AutomationAccess(deepLinks: true, deepLinksStartDictation: false, commandLine: true)
            )
            #expect(try await AutomationCenter.perform(.openSettings, source: .deepLink, on: host) == .ok)
            #expect(host.openSettingsCallCount == 1)

            await #expect(throws: AutomationError.disabled) {
                try await AutomationCenter.perform(.dictation(.start, nil), source: .deepLink, on: host)
            }
            await #expect(throws: AutomationError.disabled) {
                try await AutomationCenter.perform(.dictation(.toggle, nil), source: .deepLink, on: host)
            }
            #expect(events.withLock { $0 } == [
                .deepLinkDisabled,
                .deepLinkDictationDisabled,
                .deepLinkDictationDisabled,
            ])

            // CLI now allowed when allowCommandLine == true.
            #expect(try await AutomationCenter.perform(.listWorkflows, source: .commandLine, on: host)
                == .workflows(host.snapshot.workflows))

            // Deep link never permits status, listWorkflows, transform, or manual/focus pause.
            host.snapshot = FakeAutomationHost.makeSnapshot(
                access: AutomationAccess(deepLinks: true, deepLinksStartDictation: true, commandLine: true)
            )
            for forbidden in [
                AutomationCommand.status,
                .listWorkflows,
                .transform(text: "hello", workflow: nil),
                .setPaused(true, .manual),
                .setPaused(false, .focus),
            ] {
                await #expect(throws: AutomationError.disabled) {
                    try await AutomationCenter.perform(forbidden, source: .deepLink, on: host)
                }
            }
        }
    }

    // MARK: - Workflow resolution & selection

    @Test func workflowResolutionHandlesIDExactTrimmedFoldedAndAmbiguousNames() throws {
        let mailUpper = FakeAutomationHost.makeWorkflow(name: "Mail", isActive: true)
        let mailLower = FakeAutomationHost.makeWorkflow(name: "mail", isActive: false)
        let dupA = FakeAutomationHost.makeWorkflow(name: "Notes", isActive: false)
        let dupB = FakeAutomationHost.makeWorkflow(name: "Notes", isActive: false)
        let polish = FakeAutomationHost.makeWorkflow(name: "  Polish  ", input: .selection, readsSelection: true, isActive: false)
        let workflows = [mailUpper, mailLower, dupA, dupB, polish]

        #expect(mailUpper.detail == "Voice")
        #expect(polish.detail == "Selected text")

        #expect(try AutomationCenter.resolveWorkflow(.id(polish.id), in: workflows) == polish)
        #expect(throws: AutomationError.workflowNotFound) {
            try AutomationCenter.resolveWorkflow(.id(UUID()), in: workflows)
        }
        #expect(throws: AutomationError.workflowNotFound) {
            try AutomationCenter.resolveWorkflow(.name("   "), in: workflows)
        }
        #expect(throws: AutomationError.workflowNotFound) {
            try AutomationCenter.resolveWorkflow(.name("Missing"), in: workflows)
        }
        // Exact match wins over case-different sibling.
        #expect(try AutomationCenter.resolveWorkflow(.name("Mail"), in: workflows) == mailUpper)
        #expect(try AutomationCenter.resolveWorkflow(.name(" mail "), in: workflows) == mailLower)
        // Case-insensitive match when unique.
        #expect(try AutomationCenter.resolveWorkflow(.name("polish"), in: workflows) == polish)
        // Ambiguous exact duplicate.
        #expect(throws: AutomationError.ambiguousWorkflow) {
            try AutomationCenter.resolveWorkflow(.name("Notes"), in: workflows)
        }
        // Ambiguous case-insensitive duplicate.
        #expect(throws: AutomationError.ambiguousWorkflow) {
            try AutomationCenter.resolveWorkflow(.name("MAIL"), in: workflows)
        }
    }

    @Test func selectWorkflowEnforcesNewerBlobBusyAndHostFailureGuards() async throws {
        let first = FakeAutomationHost.makeWorkflow(name: "Translate", isActive: true)
        let second = FakeAutomationHost.makeWorkflow(name: "Polish", isActive: false)
        let host = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(
            workflows: [first, second],
            activeWorkflowID: first.id,
            hasNewerWorkflowBlob: true
        ))

        await #expect(throws: AutomationError.workflowListProtected) {
            try await AutomationCenter.perform(.selectWorkflow(.id(second.id)), source: .intent, on: host)
        }

        host.snapshot = FakeAutomationHost.makeSnapshot(
            phase: .recording,
            workflows: [first, second],
            activeWorkflowID: first.id
        )
        await #expect(throws: AutomationError.busy) {
            try await AutomationCenter.perform(.selectWorkflow(.id(second.id)), source: .intent, on: host)
        }

        host.snapshot = FakeAutomationHost.makeSnapshot(
            phase: .idle,
            workflows: [first, second],
            activeWorkflowID: first.id,
            isPastingLast: true
        )
        await #expect(throws: AutomationError.busy) {
            try await AutomationCenter.perform(.selectWorkflow(.id(second.id)), source: .intent, on: host)
        }

        host.snapshot = FakeAutomationHost.makeSnapshot(
            phase: .error,
            workflows: [first, second],
            activeWorkflowID: first.id
        )
        host.selectWorkflowResult = false
        await #expect(throws: AutomationError.workflowNotFound) {
            try await AutomationCenter.perform(.selectWorkflow(.id(second.id)), source: .intent, on: host)
        }

        host.selectWorkflowResult = true
        let outcome = try await AutomationCenter.perform(.selectWorkflow(.name("polish")), source: .intent, on: host)
        #expect(outcome == .selectedWorkflow(second))
        #expect(host.selectedWorkflowIDs.last == second.id)
    }

    // MARK: - Dictation rules & deep-link protection

    @Test func dictationStartAndToggleEnforcePauseBusySelectionAndDeepLinkDeliveryRules() async throws {
        let voice = FakeAutomationHost.makeWorkflow(name: "Voice", isActive: true)
        let explicit = FakeAutomationHost.makeWorkflow(name: "Note", isActive: false)
        let selection = FakeAutomationHost.makeWorkflow(name: "Selection", input: .selection, readsSelection: true, isActive: false)
        let contextVoice = FakeAutomationHost.makeWorkflow(name: "Reply", input: .voice, readsSelection: true, isActive: false)
        let fullAccess = AutomationAccess(deepLinks: true, deepLinksStartDictation: true, commandLine: true)
        let host = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(
            workflows: [voice, explicit, selection, contextVoice],
            activeWorkflowID: voice.id,
            access: fullAccess
        ))

        // Nil reference starts active workflow with workflowID == nil; intent uses holdsPaste: false.
        #expect(try await AutomationCenter.perform(.dictation(.start, nil), source: .intent, on: host) == .ok)
        #expect(host.startCalls == [.init(workflowID: nil, holdsPaste: false, startedByDeepLink: false)])

        // Explicit reference passes its UUID; deep link forces holdsPaste: true and startedByDeepLink: true.
        #expect(try await AutomationCenter.perform(.dictation(.start, .name("Note")), source: .deepLink, on: host) == .ok)
        #expect(host.startCalls.last == .init(workflowID: explicit.id, holdsPaste: true, startedByDeepLink: true))

        // Toggle from error starts dictation too.
        host.snapshot = FakeAutomationHost.makeSnapshot(
            phase: .error,
            workflows: [voice, explicit, selection, contextVoice],
            activeWorkflowID: voice.id,
            access: fullAccess
        )
        #expect(try await AutomationCenter.perform(.dictation(.toggle, nil), source: .commandLine, on: host) == .ok)
        #expect(host.startCalls.last == .init(workflowID: nil, holdsPaste: false, startedByDeepLink: false))

        // Refuses workflows that read selection (either input == .selection or includeSelectionContext).
        for ref in [AutomationWorkflowReference.id(selection.id), .id(contextVoice.id)] {
            await #expect(throws: AutomationError.readsSelection) {
                try await AutomationCenter.perform(.dictation(.start, ref), source: .intent, on: host)
            }
        }

        // Refuses when paused.
        host.snapshot = FakeAutomationHost.makeSnapshot(
            isPaused: true,
            workflows: [voice],
            access: fullAccess
        )
        await #expect(throws: AutomationError.paused) {
            try await AutomationCenter.perform(.dictation(.start, nil), source: .intent, on: host)
        }

        // Refuses when busy or pasting last.
        for phase in [AutomationPhase.recording, .transcribing, .translating] {
            host.snapshot = FakeAutomationHost.makeSnapshot(phase: phase, workflows: [voice], access: fullAccess)
            await #expect(throws: AutomationError.busy) {
                try await AutomationCenter.perform(.dictation(.start, nil), source: .intent, on: host)
            }
        }
        host.snapshot = FakeAutomationHost.makeSnapshot(phase: .idle, workflows: [voice], isPastingLast: true, access: fullAccess)
        await #expect(throws: AutomationError.busy) {
            try await AutomationCenter.perform(.dictation(.start, nil), source: .intent, on: host)
        }

        // Toggle refuses during transcribing / translating rather than cancelling.
        for phase in [AutomationPhase.transcribing, .translating] {
            host.snapshot = FakeAutomationHost.makeSnapshot(phase: phase, workflows: [voice], access: fullAccess)
            await #expect(throws: AutomationError.busy) {
                try await AutomationCenter.perform(.dictation(.toggle, nil), source: .intent, on: host)
            }
        }
    }

    @Test func stopToggleAndCancelProtectPhysicalHotkeyRunsFromDeepLinksAndHonorDeliveryCommitted() async throws {
        let fullAccess = AutomationAccess(deepLinks: true, deepLinksStartDictation: true, commandLine: true)
        let host = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(
            phase: .idle,
            access: fullAccess
        ))

        // Stop and cancel when idle/error are idempotent no-ops.
        for phase in [AutomationPhase.idle, .error] {
            host.snapshot = FakeAutomationHost.makeSnapshot(phase: phase, access: fullAccess)
            #expect(try await AutomationCenter.perform(.dictation(.stop, nil), source: .deepLink, on: host) == .ok)
            #expect(try await AutomationCenter.perform(.dictation(.cancel, nil), source: .deepLink, on: host) == .ok)
        }
        #expect(host.stopCallCount == 0)
        #expect(host.cancelCallCount == 0)

        // Stop when transcribing/translating is a no-op.
        host.snapshot = FakeAutomationHost.makeSnapshot(phase: .transcribing, access: fullAccess)
        #expect(try await AutomationCenter.perform(.dictation(.stop, nil), source: .intent, on: host) == .ok)
        #expect(host.stopCallCount == 0)

        // Deep link cannot stop, toggle-stop, or cancel a physical-hotkey run.
        host.snapshot = FakeAutomationHost.makeSnapshot(
            phase: .recording,
            activeRunStartedByDeepLink: false,
            access: fullAccess
        )
        await #expect(throws: AutomationError.protectedRun) {
            try await AutomationCenter.perform(.dictation(.stop, nil), source: .deepLink, on: host)
        }
        await #expect(throws: AutomationError.protectedRun) {
            try await AutomationCenter.perform(.dictation(.toggle, nil), source: .deepLink, on: host)
        }
        await #expect(throws: AutomationError.protectedRun) {
            try await AutomationCenter.perform(.dictation(.cancel, nil), source: .deepLink, on: host)
        }
        #expect(host.stopCallCount == 0)
        #expect(host.cancelCallCount == 0)

        // Intent and CLI CAN stop/toggle-stop/cancel a physical-hotkey recording.
        #expect(try await AutomationCenter.perform(.dictation(.stop, nil), source: .intent, on: host) == .ok)
        #expect(try await AutomationCenter.perform(.dictation(.toggle, nil), source: .commandLine, on: host) == .ok)
        #expect(try await AutomationCenter.perform(.dictation(.cancel, nil), source: .intent, on: host) == .ok)
        #expect(host.stopCallCount == 2)
        #expect(host.cancelCallCount == 1)

        // Deep link CAN stop, toggle-stop, and cancel a run started by a deep link.
        host.snapshot = FakeAutomationHost.makeSnapshot(
            phase: .recording,
            activeRunStartedByDeepLink: true,
            access: fullAccess
        )
        #expect(try await AutomationCenter.perform(.dictation(.stop, nil), source: .deepLink, on: host) == .ok)
        #expect(try await AutomationCenter.perform(.dictation(.toggle, nil), source: .deepLink, on: host) == .ok)
        #expect(try await AutomationCenter.perform(.dictation(.cancel, nil), source: .deepLink, on: host) == .ok)
        #expect(host.stopCallCount == 4)
        #expect(host.cancelCallCount == 2)

        // Cancel refuses once deliveryCommitted is true.
        host.snapshot = FakeAutomationHost.makeSnapshot(
            phase: .translating,
            activeRunStartedByDeepLink: true,
            activeRunDeliveryCommitted: true,
            access: fullAccess
        )
        await #expect(throws: AutomationError.alreadyDelivered) {
            try await AutomationCenter.perform(.dictation(.cancel, nil), source: .intent, on: host)
        }
        #expect(host.cancelCallCount == 2)
    }

    @Test func pauseViaDeepLinkRefusesActiveRunWhileResumeAndManualPauseSucceed() async throws {
        let fullAccess = AutomationAccess(deepLinks: true, deepLinksStartDictation: true, commandLine: true)
        let host = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(
            phase: .recording,
            access: fullAccess
        ))

        await #expect(throws: AutomationError.busy) {
            try await AutomationCenter.perform(.setPaused(true, .link), source: .deepLink, on: host)
        }
        #expect(host.pauseCalls.isEmpty)

        // Link resume is allowed even while active; manual pause cancels active run.
        #expect(try await AutomationCenter.perform(.setPaused(false, .link), source: .deepLink, on: host) == .ok)
        #expect(try await AutomationCenter.perform(.setPaused(true, .manual), source: .intent, on: host) == .ok)
        #expect(host.pauseCalls == [
            .init(paused: false, reason: .link),
            .init(paused: true, reason: .manual),
        ])

        // Link pause when idle succeeds.
        host.snapshot = FakeAutomationHost.makeSnapshot(phase: .idle, access: fullAccess)
        #expect(try await AutomationCenter.perform(.setPaused(true, .link), source: .deepLink, on: host) == .ok)
        #expect(host.pauseCalls.last == .init(paused: true, reason: .link))
    }

    // MARK: - Transform pre-checks

    @Test func transformValidatesLengthEmptyTranscribeOnlyAndMapsErrors() async throws {
        let voice = FakeAutomationHost.makeWorkflow(name: "Translate", isActive: true)
        let selection = FakeAutomationHost.makeWorkflow(name: "Summarize Selection", input: .selection, readsSelection: true, isActive: false)
        let transcribe = FakeAutomationHost.makeWorkflow(name: "Transcribe", isTranscribeOnly: true, isActive: false)
        let host = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(
            workflows: [voice, selection, transcribe],
            activeWorkflowID: voice.id
        ))

        await #expect(throws: AutomationError.emptyText) {
            try await AutomationCenter.perform(.transform(text: " \n\t ", workflow: nil), source: .intent, on: host)
        }

        let exactLimit = String(repeating: "a", count: AutomationCenter.maximumTransformCharacters)
        let exactOutcome = try await AutomationCenter.perform(
            .transform(text: "  \(exactLimit)  ", workflow: nil),
            source: .intent,
            on: host
        )
        #expect(exactOutcome == .transformed("transformed:\(exactLimit)"))
        #expect(host.transformCalls.last == .init(text: exactLimit, workflowID: voice.id))

        let overLimit = String(repeating: "a", count: AutomationCenter.maximumTransformCharacters + 1)
        await #expect(throws: AutomationError.textTooLong) {
            try await AutomationCenter.perform(.transform(text: overLimit, workflow: nil), source: .intent, on: host)
        }

        await #expect(throws: AutomationError.noTextTransformation) {
            try await AutomationCenter.perform(.transform(text: "hello", workflow: .id(transcribe.id)), source: .intent, on: host)
        }

        // Selection workflows are permitted for explicit TransformText input.
        let selectionOutcome = try await AutomationCenter.perform(
            .transform(text: "hello", workflow: .id(selection.id)),
            source: .intent,
            on: host
        )
        #expect(selectionOutcome == .transformed("transformed:hello"))

        // Error mapping: AutomationError passes through, CancellationError maps to .cancelled, unknown maps to .failed.
        host.transformHandler = { _, _ in throw AutomationError.busy }
        await #expect(throws: AutomationError.busy) {
            try await AutomationCenter.perform(.transform(text: "hi", workflow: nil), source: .intent, on: host)
        }
        host.transformHandler = { _, _ in throw CancellationError() }
        await #expect(throws: AutomationError.transformFailed(.cancelled)) {
            try await AutomationCenter.perform(.transform(text: "hi", workflow: nil), source: .intent, on: host)
        }
        host.transformHandler = { _, _ in throw FakeFailure.transformer }
        await #expect(throws: AutomationError.transformFailed(.failed)) {
            try await AutomationCenter.perform(.transform(text: "hi", workflow: nil), source: .intent, on: host)
        }
    }

    // MARK: - Registry, errors & log

    @Test func registryPrefersTaskLocalScopeAndUnregistersOnlyMatchingHost() throws {
        let registry = AutomationRegistry()
        #expect(registry.currentHost() == nil)
        #expect(throws: AutomationError.unavailable) {
            _ = try registry.requireHost()
        }

        let hostA = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot())
        let hostB = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot())
        registry.register(hostA)
        #expect(try registry.requireHost() === hostA)

        // Unregistering a different host leaves hostA intact.
        registry.unregister(hostB)
        #expect(registry.currentHost() === hostA)

        // Task-local scope overrides registered host.
        AutomationScope.$host.withValue(hostB) {
            #expect(registry.currentHost() === hostB)
        }
        #expect(registry.currentHost() === hostA)

        registry.unregister(hostA)
        #expect(registry.currentHost() == nil)
    }

    @Test func automationErrorsHaveDistinctCodesAndStaticMessages() {
        let errors: [AutomationError] = [
            .unavailable, .disabled, .paused, .busy, .alreadyDelivered, .protectedRun,
            .readsSelection, .workflowNotFound, .ambiguousWorkflow, .workflowListProtected,
            .emptyText, .textTooLong, .noTextTransformation,
            .transformFailed(.notConfigured), .transformFailed(.missingProfile),
            .transformFailed(.cannotConnect), .transformFailed(.timedOut),
            .transformFailed(.apiKeyRejected), .transformFailed(.rateLimited),
            .transformFailed(.providerError), .transformFailed(.emptyResponse),
            .transformFailed(.filtered), .transformFailed(.tooLarge),
            .transformFailed(.cliUnavailable), .transformFailed(.onDeviceUnavailable),
            .transformFailed(.contextExceeded), .transformFailed(.cancelled),
            .transformFailed(.failed),
        ]
        let codes = Set(errors.map(\.code))
        #expect(codes.count == errors.count)
        for error in errors {
            #expect(error.code.isEmpty == false)
            #expect(error.message.isEmpty == false)
            #expect(error.errorDescription == error.message)
        }
    }

    @Test nonisolated func automationLogWritesContentFreeEventToLoggerWhenNoSinkIsBound() throws {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "SyrupAutomationLogProbe-\(UUID())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let probeSource = """
        import Foundation
        import Synchronization

        struct Logger: Sendable {
            static let notices = Mutex<[String]>([])
            init(subsystem: String, category: String) {}
            func notice(_ message: String) { Self.notices.withLock { $0.append(message) } }
        }
        enum LogPrivacy { case `public` }
        extension String.StringInterpolation {
            mutating func appendInterpolation(_ value: String, privacy: LogPrivacy) { appendLiteral(value) }
        }

        @main struct Probe {
            static func main() {
                AutomationLog.record(.controlServerStarted)
                print(Logger.notices.withLock { $0.joined(separator: ",") })
            }
        }
        """
        let probeFile = scratch.appending(path: "Probe.swift")
        try probeSource.write(to: probeFile, atomically: true, encoding: .utf8)
        let executable = scratch.appending(path: "probe")

        func run(_ tool: String, _ args: [String]) throws -> (Int32, String) {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(filePath: tool)
            process.arguments = args
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: output, as: UTF8.self))
        }

        let compile = try run("/usr/bin/xcrun", [
            "swiftc", "-swift-version", "6", "-parse-as-library",
            root.appending(path: "Sources/Automation/AutomationLog.swift").path,
            probeFile.path,
            "-o", executable.path,
        ])
        try #require(compile.0 == 0, "\(compile.1)")
        let exec = try run(executable.path, [])
        try #require(exec.0 == 0, "\(exec.1)")
        #expect(exec.1.trimmingCharacters(in: .whitespacesAndNewlines) == "automation_event=control_server_started")
    }
}

@MainActor
private final class PauseRegistrationSpy: HotkeyRegistering {
    var enabled: Set<KeyboardShortcuts.Name> = []
    func onKeyDown(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {}
    func onKeyUp(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) {}
    func enable(_ name: KeyboardShortcuts.Name) { enabled.insert(name) }
    func disable(_ name: KeyboardShortcuts.Name) { enabled.remove(name) }
}
