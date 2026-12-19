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
