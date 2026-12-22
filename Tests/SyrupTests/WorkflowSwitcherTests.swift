import Foundation
import Synchronization
import Testing
@testable import Syrup

struct WorkflowSwitcherStateTests {
    private func makeWorkflow(
        name: String,
        kind: WorkflowKind = .transcribeOnly(cleanup: true),
        input: WorkflowInput = .voice,
        locale: String = "en-US"
    ) -> Workflow {
        Workflow(
            id: UUID(),
            name: name,
            kind: kind,
            dictationLocaleID: locale,
            translationProvider: nil,
            input: input
        )
    }

    @Test func emptyInputReturnsNil() {
        #expect(WorkflowSwitcherState(rows: [], activeID: UUID()) == nil)
        #expect(WorkflowSwitcherState(workflows: [], activeID: UUID()) == nil)
    }

    @Test func initialHighlightMatchesActiveIDOrFallsBackToZeroAndPreservesCheckmark() throws {
        let first = makeWorkflow(name: "First")
        let second = makeWorkflow(
            name: "Second",
            kind: .custom(instruction: "Summarize", enforceOutputContract: true),
            input: .selection
        )
        let third = makeWorkflow(name: "")

        let state = try #require(
            WorkflowSwitcherState(workflows: [first, second, third], activeID: second.id, routedWorkflowID: first.id)
        )
        #expect(state.selectedIndex == 1)
        #expect(state.highlightedWorkflowID == second.id)
        #expect(state.rows.map(\.name) == ["First", "Second", "Untitled"])
        #expect(state.rows.map(\.input) == [.voice, .selection, .voice])
        #expect(state.rows.map(\.ordinal) == [1, 2, 3])
        #expect(state.rows.map(\.isActive) == [false, true, false])
        #expect(state.rows.map(\.isRoutedAppWorkflow) == [true, false, false])
        #expect(state.routeNote == "Dictate in this app stays on First. This changes the default.")

        // Missing activeID falls back to index 0; empty routed workflow name normalizes to "Untitled".
        let fallback = try #require(
            WorkflowSwitcherState(workflows: [first, third], activeID: UUID(), routedWorkflowID: third.id)
        )
        #expect(fallback.selectedIndex == 0)
        #expect(fallback.highlightedWorkflowID == first.id)
        #expect(fallback.routeNote == "Dictate in this app stays on Untitled. This changes the default.")

        // Unknown or nil routedWorkflowID produces nil route note.
        let unrouted = try #require(
            WorkflowSwitcherState(workflows: [first, second], activeID: first.id, routedWorkflowID: UUID())
        )
        #expect(unrouted.routeNote == nil)
        #expect(unrouted.rows.allSatisfy { $0.isRoutedAppWorkflow == false })
        #expect(WorkflowSwitcherState.routeNote(for: nil) == nil)
    }

    @Test func ordinalsStopAtNineAndReduceWrapsAndHandlesBounds() throws {
        let workflows = (1...11).map { makeWorkflow(name: "Workflow \($0)") }
        var state = try #require(
            WorkflowSwitcherState(workflows: workflows, activeID: workflows[0].id)
        )
        #expect(state.rows.prefix(9).map(\.ordinal) == [1, 2, 3, 4, 5, 6, 7, 8, 9])
        #expect(state.rows[9].ordinal == nil)
        #expect(state.rows[10].ordinal == nil)

        // Wrap up from index 0 -> last index.
        #expect(state.reduce(.moveUp) == .highlight(workflows[10].id))
        #expect(state.selectedIndex == 10)
        // Checkmark stays on original active workflow while highlight moves.
        #expect(state.rows[0].isActive)
        #expect(state.rows[10].isActive == false)

        // Wrap down from last index -> index 0.
        #expect(state.reduce(.moveDown) == .highlight(workflows[0].id))
        #expect(state.selectedIndex == 0)

        // Normal moveDown and chooseHighlighted.
        #expect(state.reduce(.moveDown) == .highlight(workflows[1].id))
        #expect(state.reduce(.chooseHighlighted) == .choose(workflows[1].id))

        // Ordinals 1 and 9 choose rows 0 and 8; out-of-range ordinals (0, 10, > count) are .none.
        #expect(state.reduce(.chooseOrdinal(1)) == .choose(workflows[0].id))
        #expect(state.reduce(.chooseOrdinal(9)) == .choose(workflows[8].id))
        #expect(state.reduce(.chooseOrdinal(0)) == .none)
        #expect(state.reduce(.chooseOrdinal(12)) == .none)
        #expect(state.reduce(.dismiss) == .dismiss)
        #expect(state.reduce(.ignored) == .none)

        // Short list rejects ordinals past count.
        var shortState = try #require(
            WorkflowSwitcherState(workflows: Array(workflows.prefix(2)), activeID: workflows[0].id)
        )
        #expect(shortState.reduce(.chooseOrdinal(2)) == .choose(workflows[1].id))
        #expect(shortState.reduce(.chooseOrdinal(3)) == .none)
    }

    @Test func keyMapHandlesNavigationConfirmDismissDigitsAzertyAndModifiers() {
        // Navigation: arrows, Tab / Shift-Tab, layout-safe Ctrl-P / Ctrl-N.
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 126, characters: nil, charactersIgnoringModifiers: nil, modifiers: [], isRepeat: false) == .moveUp)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 126, characters: nil, charactersIgnoringModifiers: nil, modifiers: [], isRepeat: true) == .moveUp)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 126, characters: nil, charactersIgnoringModifiers: nil, modifiers: [.command], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 125, characters: nil, charactersIgnoringModifiers: nil, modifiers: [], isRepeat: false) == .moveDown)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 125, characters: nil, charactersIgnoringModifiers: nil, modifiers: [.shift], isRepeat: false) == .ignored)

        #expect(WorkflowSwitcherKeyMap.map(keyCode: 48, characters: "\t", charactersIgnoringModifiers: "\t", modifiers: [], isRepeat: false) == .moveDown)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 48, characters: "\u{19}", charactersIgnoringModifiers: "\t", modifiers: [.shift], isRepeat: false) == .moveUp)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 48, characters: "\t", charactersIgnoringModifiers: "\t", modifiers: [.command], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 48, characters: "\t", charactersIgnoringModifiers: "\t", modifiers: [.control], isRepeat: false) == .ignored)

        // Ctrl-P / Ctrl-N: characters is control code in AppKit; charactersIgnoringModifiers carries layout letter (even on Dvorak).
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 33, characters: "\u{10}", charactersIgnoringModifiers: "p", modifiers: [.control], isRepeat: false) == .moveUp)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 33, characters: "\u{10}", charactersIgnoringModifiers: "P", modifiers: [.control], isRepeat: false) == .moveUp)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 38, characters: "\u{0E}", charactersIgnoringModifiers: "n", modifiers: [.control], isRepeat: false) == .moveDown)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 38, characters: "n", charactersIgnoringModifiers: nil, modifiers: [.control], isRepeat: false) == .moveDown)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 33, characters: "x", charactersIgnoringModifiers: "x", modifiers: [.control], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 33, characters: "\u{10}", charactersIgnoringModifiers: "p", modifiers: [.control, .shift], isRepeat: false) == .ignored)

        // Return (36) and Keypad Enter (76): non-repeat, no modifiers.
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 36, characters: "\r", charactersIgnoringModifiers: "\r", modifiers: [], isRepeat: false) == .chooseHighlighted)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 76, characters: "\u{03}", charactersIgnoringModifiers: "\u{03}", modifiers: [], isRepeat: false) == .chooseHighlighted)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 36, characters: "\r", charactersIgnoringModifiers: "\r", modifiers: [], isRepeat: true) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 76, characters: "\u{03}", charactersIgnoringModifiers: "\u{03}", modifiers: [], isRepeat: true) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 36, characters: "\r", charactersIgnoringModifiers: "\r", modifiers: [.shift], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 36, characters: "\r", charactersIgnoringModifiers: "\r", modifiers: [.command], isRepeat: false) == .ignored)

        // Escape (53): no Cmd/Opt/Ctrl (Shift+Esc still dismisses).
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 53, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", modifiers: [], isRepeat: false) == .dismiss)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 53, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", modifiers: [.shift], isRepeat: false) == .dismiss)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 53, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", modifiers: [.command], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 53, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", modifiers: [.option], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 53, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", modifiers: [.control], isRepeat: false) == .ignored)

        // Digits 1...9 by character, keypad, AZERTY Shift+digit, and unshifted AZERTY keycode fallback.
        for digit in 1...9 {
            #expect(WorkflowSwitcherKeyMap.map(keyCode: 0, characters: "\(digit)", charactersIgnoringModifiers: "\(digit)", modifiers: [], isRepeat: false) == .chooseOrdinal(digit))
            // AZERTY Shift+number produces digit character.
            #expect(WorkflowSwitcherKeyMap.map(keyCode: 0, characters: "\(digit)", charactersIgnoringModifiers: "&", modifiers: [.shift], isRepeat: false) == .chooseOrdinal(digit))
            // Repeat and Cmd/Opt/Ctrl combos are ignored.
            #expect(WorkflowSwitcherKeyMap.map(keyCode: 18, characters: "\(digit)", charactersIgnoringModifiers: "\(digit)", modifiers: [], isRepeat: true) == .ignored)
            #expect(WorkflowSwitcherKeyMap.map(keyCode: 18, characters: "\(digit)", charactersIgnoringModifiers: "\(digit)", modifiers: [.command], isRepeat: false) == .ignored)
            #expect(WorkflowSwitcherKeyMap.map(keyCode: 18, characters: "\(digit)", charactersIgnoringModifiers: "\(digit)", modifiers: [.option], isRepeat: false) == .ignored)
            #expect(WorkflowSwitcherKeyMap.map(keyCode: 18, characters: "\(digit)", charactersIgnoringModifiers: "\(digit)", modifiers: [.control], isRepeat: false) == .ignored)
        }

        // Unshifted AZERTY top-row keycodes 18, 19, 20, 21, 23, 22, 26, 28, 25 -> 1...9 when modifiers.isEmpty.
        let azertyCodes: [(UInt16, String, Int)] = [
            (18, "&", 1), (19, "é", 2), (20, "\"", 3), (21, "'", 4), (23, "(", 5),
            (22, "§", 6), (26, "è", 7), (28, "!", 8), (25, "ç", 9),
        ]
        for (code, char, expected) in azertyCodes {
            #expect(WorkflowSwitcherKeyMap.map(keyCode: code, characters: char, charactersIgnoringModifiers: char, modifiers: [], isRepeat: false) == .chooseOrdinal(expected))
            // With Shift (e.g., QWERTY Shift+1 = "!"), keycode fallback is disabled.
            #expect(WorkflowSwitcherKeyMap.map(keyCode: code, characters: "!", charactersIgnoringModifiers: "1", modifiers: [.shift], isRepeat: false) == .ignored)
        }

        // Keypad keycodes 83..89, 91, 92 -> 1...9 when characters is absent.
        let keypadCodes: [(UInt16, Int)] = [
            (83, 1), (84, 2), (85, 3), (86, 4), (87, 5), (88, 6), (89, 7), (91, 8), (92, 9),
        ]
        for (code, expected) in keypadCodes {
            #expect(WorkflowSwitcherKeyMap.map(keyCode: code, characters: nil, charactersIgnoringModifiers: nil, modifiers: [], isRepeat: false) == .chooseOrdinal(expected))
        }

        // "0", multi-scalar emoji, and unrelated letters / shortcuts are ignored.
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 29, characters: "0", charactersIgnoringModifiers: "0", modifiers: [], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 0, characters: "1\u{FE0F}\u{20E3}", charactersIgnoringModifiers: "1\u{FE0F}\u{20E3}", modifiers: [], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 0, characters: "12", charactersIgnoringModifiers: "12", modifiers: [], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 0, characters: ":", charactersIgnoringModifiers: ":", modifiers: [], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 12, characters: "q", charactersIgnoringModifiers: "q", modifiers: [.command], isRepeat: false) == .ignored)
        #expect(WorkflowSwitcherKeyMap.map(keyCode: 0, characters: "a", charactersIgnoringModifiers: "a", modifiers: [], isRepeat: false) == .ignored)
    }

    @MainActor
    @Test func selectDefaultWorkflowValidatesMembershipPreparesLocaleAndRefreshesHotkeys() async {
        let settings = makeTestSettings()
        let first = Workflow(
            id: UUID(),
            name: "Portuguese",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "pt-BR",
            translationProvider: nil
        )
        let second = Workflow(
            id: UUID(),
            name: "French",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "fr-FR",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(workflows: [first, second], activeWorkflowID: first.id)

        let prepared = Mutex<[String]>([])
        let state = AppState.fixture(
            settings: settings,
            transcriberAssetManager: TranscriberAssetManager(prepare: { localeID in
                prepared.withLock { $0.append(localeID) }
                return .installed("Locale:\(localeID)")
            })
        )
        let registration = RegistrationSpy()
        state.installHotkeys(registration: registration)
        prepared.withLock { $0.removeAll() }

        // Unknown ID is rejected without changing active workflow or preparing locales.
        #expect(state.selectDefaultWorkflow(id: UUID()) == false)
        #expect(settings.activeWorkflow.id == first.id)
        #expect(state.transcriberAssetManager.selectedLocaleAssetState == .unknown)
        #expect(prepared.withLock { $0 }.isEmpty)

        // Adding a workflow before selectDefaultWorkflow verifies refreshWorkflowHotkeys() actually runs.
        let third = Workflow(
            id: UUID(),
            name: "German",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "de-DE",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(workflows: [first, second, third], activeWorkflowID: first.id)
        #expect(registration.enabled.contains(.dictateWorkflow(third.id)) == false)

        // Valid ID updates active workflow, prepares its dictation locale, and refreshes hotkeys.
        #expect(state.selectDefaultWorkflow(id: second.id) == true)
        #expect(settings.activeWorkflow.id == second.id)
        #expect(await eventually {
            state.transcriberAssetManager.selectedLocaleAssetState == .installed("Locale:fr-FR")
        })
        #expect(prepared.withLock { $0.contains("fr-FR") })
        #expect(registration.enabled.contains(.dictateWorkflow(third.id)))

        // ActiveWorkflowBindings.workflow delegates to the shared setter.
        let bindings = ActiveWorkflowBindings(state: state)
        bindings.workflow.wrappedValue = third.id
        #expect(settings.activeWorkflow.id == third.id)
        #expect(await eventually {
            state.transcriberAssetManager.selectedLocaleAssetState == .installed("Locale:de-DE")
        })
        #expect(prepared.withLock { $0.contains("de-DE") })
    }
}

@MainActor
struct WorkflowSwitcherIntegrationTests {
    private func makeSettingsWithWorkflows() -> (AppSettings, Workflow, Workflow) {
        let settings = makeTestSettings()
        let first = Workflow(
            id: UUID(),
            name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "pt-BR",
            translationProvider: nil
        )
        let second = Workflow(
            id: UUID(),
            name: "Polish",
            kind: .polish(intensity: .standard, tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(workflows: [first, second], activeWorkflowID: first.id)
        return (settings, first, second)
    }

    @Test func toggleOpensChoosesDefaultWithoutStartingRunAndClosesOnSecondToggle() async {
        let (settings, first, second) = makeSettingsWithWorkflows()
        let switcher = SpyWorkflowSwitcher()
        let recorder = FakeRecorder()
        var frontmostBundleIDRequests: [Bool] = []
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            workflowSwitcher: switcher,
            frontmostApplication: { includeBundleID in
                frontmostBundleIDRequests.append(includeBundleID)
                return (includeBundleID ? "com.example.App" : nil, 42)
            }
        )

        #expect(state.canToggleWorkflowSwitcher == true)
        #expect(state.isWorkflowSwitcherVisible == false)

        // Without appRouting, bundleID is not requested.
        state.toggleWorkflowSwitcher()
        #expect(state.isWorkflowSwitcherVisible == true)
        #expect(switcher.presentations.count == 1)
        #expect(frontmostBundleIDRequests == [false])
        #expect(switcher.presentations[0].routeNote == nil)

        // Second toggle while open dismisses HUD.
        state.toggleWorkflowSwitcher()
        #expect(state.isWorkflowSwitcherVisible == false)
        #expect(switcher.dismissCount == 1)
        // Redundant dismiss is a no-op.
        state.dismissWorkflowSwitcher()
        #expect(switcher.dismissCount == 1)

        // With appRouting, bundleID is read and route note is shown.
        settings.workflowList.routeApplication("com.example.App", to: first.id)
        state.toggleWorkflowSwitcher()
        #expect(frontmostBundleIDRequests == [false, true])
        #expect(switcher.presentations.last?.routeNote == "Dictate in this app stays on Translate. This changes the default.")

        // Choosing a workflow updates default without starting dictation.
        switcher.completeLast(with: .chosen(second.id))
        #expect(state.isWorkflowSwitcherVisible == false)
        #expect(settings.activeWorkflow.id == second.id)
        #expect(state.pipelineState == .idle)
        #expect(recorder.startCallCount == 0)

        // Dismissing from HUD leaves active workflow unchanged.
        state.toggleWorkflowSwitcher()
        switcher.completeLast(with: .dismissed)
        #expect(state.isWorkflowSwitcherVisible == false)
        #expect(settings.activeWorkflow.id == second.id)

        // Key refusal clears session immediately.
        switcher.allowsPresentation = false
        state.toggleWorkflowSwitcher()
        #expect(state.isWorkflowSwitcherVisible == false)
    }

    @Test func sessionValidationBlocksStaleCallbacksAndGenerationMismatch() {
        let (settings, first, second) = makeSettingsWithWorkflows()
        let switcher = SpyWorkflowSwitcher()
        let state = AppState.fixture(settings: settings, workflowSwitcher: switcher)

        state.toggleWorkflowSwitcher()
        let firstHandler = switcher.handlers[0]
        state.dismissWorkflowSwitcher()

        // Open a second session; stale callback from first session must neither commit nor close second session.
        state.toggleWorkflowSwitcher()
        #expect(state.isWorkflowSwitcherVisible == true)
        firstHandler(.chosen(second.id))
        #expect(settings.activeWorkflow.id == first.id)
        #expect(state.isWorkflowSwitcherVisible == true)

        // Bumping configurationImportGeneration prevents commit even for current session callback.
        settings.configurationImportGeneration += 1
        switcher.completeLast(with: .chosen(second.id))
        #expect(settings.activeWorkflow.id == first.id)
        #expect(state.isWorkflowSwitcherVisible == false)
    }

    @Test func eligibilityGateRejectsBusyPausedPastingAndActiveRun() async {
        let (settings, _, _) = makeSettingsWithWorkflows()
        settings.autoPasteEnabled = true
        settings.pinDeliveryTarget = true
        let history = HistoryStore()
        history.append(successfulRecord(output: "Last output"))
        let switcher = SpyWorkflowSwitcher()

        var releasePasteCapture: CheckedContinuation<DeliveryTarget?, Never>?
        let state = AppState.fixture(
            settings: settings,
            history: history,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.suspended),
            autoPaster: SpyAutoPaster(isTrusted: true),
            workflowSwitcher: switcher,
            captureDeliveryTarget: { _ in
                await withCheckedContinuation { continuation in
                    releasePasteCapture = continuation
                }
            }
        )

        // Paused blocks toggle.
        state.isHotkeyPaused = true
        #expect(state.canToggleWorkflowSwitcher == false)
        state.toggleWorkflowSwitcher()
        #expect(switcher.presentations.isEmpty)
        state.isHotkeyPaused = false
        #expect(state.canToggleWorkflowSwitcher == true)

        // Active Paste Last blocks toggle and dismisses an open HUD synchronously BEFORE captureDeliveryTarget.
        state.toggleWorkflowSwitcher()
        #expect(state.isWorkflowSwitcherVisible == true)
        let pasteTask = Task { await state.pasteLastResult() }
        await eventually { releasePasteCapture != nil }
        #expect(state.isWorkflowSwitcherVisible == false)
        #expect(state.results.isPastingLast == true)
        #expect(state.canToggleWorkflowSwitcher == false)
        state.toggleWorkflowSwitcher()
        #expect(switcher.presentations.count == 1)
        releasePasteCapture?.resume(returning: DeliveryTarget(checkCurrent: { true }))
        await pasteTask.value
        #expect(state.results.isPastingLast == false)
        #expect(state.canToggleWorkflowSwitcher == true)

        // Active recording blocks toggle.
        state.triggerPressed()
        #expect(state.pipelineState == .recording)
        #expect(state.canToggleWorkflowSwitcher == false)
        state.cancelRequested()
        await state.waitForPendingWork()
        #expect(state.canToggleWorkflowSwitcher == true)

        // Non-nil activeRun blocks toggle even if pipelineState is idle.
        let dummyRun = PipelineRun(
            configuration: settings.runConfiguration(workflowID: nil),
            triggerWorkflowID: nil,
            triggeredAt: ContinuousClock.now,
            settings: settings,
            activities: ProcessInfo.processInfo
        )
        state.activeRun = dummyRun
        #expect(state.pipelineState == .idle)
        #expect(state.canToggleWorkflowSwitcher == false)
        dummyRun.endActivity()
        state.activeRun = nil
        #expect(state.canToggleWorkflowSwitcher == true)
    }

    @Test func synchronousDismissalRunsBeforeRunCaptureAndOnPauseWorkflowChangesAndTermination() async throws {
        let (settings, first, second) = makeSettingsWithWorkflows()
        let history = HistoryStore()
        let failedRecord = DictationRecord(
            id: UUID(),
            finishedAt: Date.now,
            transcript: "hello",
            output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Failed"),
            provider: .openAICompatible
        )
        history.append(successfulRecord(output: "Previous"))
        history.append(failedRecord)

        let switcher = SpyWorkflowSwitcher()
        var switcherVisibleDuringFrontmostRead: [Bool] = []
        let state = AppState.fixture(
            settings: settings,
            history: history,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.suspended),
            transformer: FakeTextTransformer(.suspended),
            workflowSwitcher: switcher,
            frontmostApplication: { _ in
                switcherVisibleDuringFrontmostRead.append(switcher.isOpen)
                return (nil, 100)
            }
        )

        // 1. startRun dismisses HUD synchronously BEFORE resolvedWorkflow reads frontmostApplication.
        state.toggleWorkflowSwitcher()
        switcherVisibleDuringFrontmostRead.removeAll()
        state.triggerPressed()
        #expect(state.isWorkflowSwitcherVisible == false)
        #expect(switcherVisibleDuringFrontmostRead == [false])
        state.cancelRequested()
        await state.waitForPendingWork()

        // 2. startRevision dismisses HUD synchronously.
        state.toggleWorkflowSwitcher()
        state.startRevision()
        #expect(state.isWorkflowSwitcherVisible == false)
        state.cancelRequested()
        await state.waitForPendingWork()

        // 3. retryTranslation dismisses HUD synchronously.
        state.toggleWorkflowSwitcher()
        state.retryTranslation(recordID: failedRecord.id)
        #expect(state.isWorkflowSwitcherVisible == false)
        state.cancelRequested()
        await state.waitForPendingWork()

        // 4. runAgain dismisses HUD synchronously.
        state.toggleWorkflowSwitcher()
        state.runAgain(recordID: failedRecord.id, workflowID: second.id)
        #expect(state.isWorkflowSwitcherVisible == false)
        state.cancelRequested()
        await state.waitForPendingWork()

        // 5. isHotkeyPaused = true dismisses HUD.
        state.toggleWorkflowSwitcher()
        state.isHotkeyPaused = true
        #expect(state.isWorkflowSwitcherVisible == false)
        state.isHotkeyPaused = false

        // 6. Workflow edit / reorder / import dismisses HUD even when Settings is unmounted.
        state.toggleWorkflowSwitcher()
        settings.moveWorkflows(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(state.isWorkflowSwitcherVisible == false)

        state.toggleWorkflowSwitcher()
        let config = try settings.portableConfiguration()
        let (keychain, secretDir) = temporaryKeychainStore()
        defer { try? FileManager.default.removeItem(at: secretDir) }
        _ = try settings.applyConfiguration(config, keychainStore: keychain)
        #expect(state.isWorkflowSwitcherVisible == false)

        // 7. prepareForTermination dismisses HUD.
        state.toggleWorkflowSwitcher()
        await state.prepareForTermination()
        #expect(state.isWorkflowSwitcherVisible == false)

        // Restore first workflow active just to ensure it's unused-warning free.
        #expect(settings.workflowList.workflows.contains(where: { $0.id == first.id }))
    }

    @Test func hotkeyArbitrationChecksEligibilityBeforeSuppressingModifierAndDismissesOnHoldQualified() async {
        let (settings, first, _) = makeSettingsWithWorkflows()
        settings.modifierTrigger = .rightCommand
        settings.hotkeyMode = .hold
        let switcher = SpyWorkflowSwitcher()
        let registration = RegistrationSpy()
        var currentSample = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 0)
        let monitor = FnKeyMonitor(trigger: .rightCommand, sample: { _ in currentSample })
        defer { monitor.stop() }

        var switcherVisibleDuringFrontmostRead: [Bool] = []
        let state = AppState.fixture(
            settings: settings,
            audioRecorder: FakeRecorder(),
            transcriber: FakeTranscriber(.suspended),
            workflowSwitcher: switcher,
            frontmostApplication: { _ in
                switcherVisibleDuringFrontmostRead.append(switcher.isOpen)
                return (nil, 55)
            }
        )
        let controller = HotkeyController(
            appState: state,
            registration: registration,
            fnKeyMonitor: monitor,
            isTypingInSyrup: { false }
        )
        state.install(controller)

        // 1. Pressing .switchWorkflow while idle opens HUD and clears armed modifier double-tap.
        currentSample = FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 1.0)
        monitor.poll()
        currentSample = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 1.1)
        monitor.poll() // First tap arms double-tap.

        registration.fireKeyDown(.switchWorkflow)
        await eventually { state.isWorkflowSwitcherVisible }

        // A quick second tap after .switchWorkflow must NOT start a double-tap latched recording because
        // suppressModifierForCarbonShortcut() cleared double-tap arming!
        currentSample = FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 1.2)
        monitor.poll()
        currentSample = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 1.25)
        monitor.poll()
        #expect(state.pipelineState == .idle)

        // Pressing .switchWorkflow again while HUD is open toggles it closed.
        registration.fireKeyDown(.switchWorkflow)
        await eventually { state.isWorkflowSwitcherVisible == false }

        // 2. Right-⌘ .holdQualified dismisses an open HUD synchronously BEFORE resolvedWorkflow captures frontmost app.
        state.toggleWorkflowSwitcher()
        #expect(switcher.isOpen == true)
        switcherVisibleDuringFrontmostRead.removeAll()
        currentSample = FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 2.0)
        monitor.poll()
        currentSample = FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 2.35)
        monitor.poll()
        #expect(state.pipelineState == .recording)
        #expect(state.isWorkflowSwitcherVisible == false)
        // Read once: the run uses what the hold already resolved.
        #expect(switcherVisibleDuringFrontmostRead == [false])

        // 3. CRITICAL: Pressing .switchWorkflow while Right-⌘ hold is actively recording must NOT cancel the recording!
        let runID = state.activeRunID
        registration.fireKeyDown(.switchWorkflow)
        for _ in 0..<5 { await Task.yield() }
        #expect(state.pipelineState == .recording)
        #expect(state.activeRunID == runID)
        #expect(state.isWorkflowSwitcherVisible == false)

        // End recording cleanly.
        state.cancelRequested()
        await state.waitForPendingWork()
        currentSample = FnKeySample(isFnDown: false, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 2.5)
        monitor.poll()

        // 4. Right-⌘ .holdQualified dismisses HUD even when resolved workflow is .selection (which does not start a voice run).
        settings.updateWorkflow(id: first.id) { $0.input = .selection }
        state.toggleWorkflowSwitcher()
        #expect(state.isWorkflowSwitcherVisible == true)
        currentSample = FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 3.0)
        monitor.poll()
        currentSample = FnKeySample(isFnDown: true, hasOtherModifiers: false, secondsSinceKeyDown: 100, time: 3.35)
        monitor.poll()
        #expect(state.isWorkflowSwitcherVisible == false)
        #expect(state.pipelineState == .idle)
    }
}

@MainActor
private final class SpyWorkflowSwitcher: WorkflowSwitcherPresenting {
    var allowsPresentation = true
    private(set) var isOpen = false
    private(set) var presentations: [WorkflowSwitcherState] = []
    private(set) var handlers: [@MainActor (WorkflowSwitcherResult) -> Void] = []
    private(set) var dismissCount = 0

    func present(
        _ state: WorkflowSwitcherState,
        onResult: @escaping @MainActor (WorkflowSwitcherResult) -> Void
    ) -> Bool {
        presentations.append(state)
        handlers.append(onResult)
        guard allowsPresentation else {
            isOpen = false
            return false
        }
        isOpen = true
        return true
    }

    func dismiss() {
        isOpen = false
        dismissCount += 1
    }

    func completeLast(with result: WorkflowSwitcherResult) {
        isOpen = false
        handlers.last?(result)
    }
}
