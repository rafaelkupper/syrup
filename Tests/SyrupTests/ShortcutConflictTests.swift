import Foundation
import KeyboardShortcuts
import Testing
@testable import Syrup

/// A shortcut runs one Syrup action. The shortcut fields use this to refuse one that is taken. These
/// tests pass in what is assigned and never touch the shortcuts stored on this Mac.
@MainActor
struct ShortcutConflictTests {
    private let optionP = KeyboardShortcuts.Shortcut(.p, modifiers: [.option])
    private let mail = workflow("Mail")
    private let notes = workflow("Notes")
    private var workflows: [Workflow] { [mail, notes] }

    @Test func everyActionThatHasAShortcutIsNamed() {
        let actions = ShortcutConflicts.actions(workflows: workflows)
        #expect(actions.map(\.name) == [
            .dictate, .dictateAndSend, .revise, .pasteLast, .switchWorkflow, .cancelDictation,
            .dictateWorkflow(mail.id), .dictateWorkflow(notes.id),
        ])
        #expect(actions.map(\.title) == [
            "Dictate", "Dictate & Send", "Revise last result", "Paste last result", "Switch default workflow",
            "Cancel", "the workflow “Mail”", "the workflow “Notes”",
        ])
    }

    @Test func aShortcutOneActionHasIsTakenForEveryOther() {
        let names = ShortcutConflicts.actions(workflows: workflows).map(\.name)
        for owner in names {
            for name in names {
                #expect(
                    self.owner(of: optionP, besides: name, assigned: [owner: optionP]) == (name == owner ? nil : owner),
                    "\(name.rawValue) against \(owner.rawValue)"
                )
            }
        }
    }

    @Test func aFreeShortcutHasNoOwner() {
        let assigned: [KeyboardShortcuts.Name: KeyboardShortcuts.Shortcut] = [
            .dictate: optionP,
            .revise: .init(.r, modifiers: [.option]),
        ]
        // Clearing a shortcut, the same key with other modifiers, and another key.
        #expect(owner(of: nil, besides: .pasteLast, assigned: assigned) == nil)
        #expect(owner(of: .init(.p, modifiers: [.option, .shift]), besides: .pasteLast, assigned: assigned) == nil)
        #expect(owner(of: .init(.o, modifiers: [.option]), besides: .pasteLast, assigned: assigned) == nil)
    }

    /// The shortcut of a deleted workflow can stay in storage, where nothing listens for it.
    @Test func aDeletedWorkflowsShortcutIsFree() {
        let deleted = Self.workflow("Deleted")
        #expect(owner(of: optionP, besides: .dictate, assigned: [.dictateWorkflow(deleted.id): optionP]) == nil)
    }

    @Test func theFieldSaysWhichActionHasTheShortcut() {
        #expect(HotkeySettingsCopy.refusedShortcut("⌥P", usedBy: "Dictate") == "⌥P is already used by Dictate.")
        #expect(HotkeySettingsCopy.sharedShortcut(with: "Dictate") == "Also used by Dictate. Change one of them.")
    }

    private func owner(
        of shortcut: KeyboardShortcuts.Shortcut?,
        besides name: KeyboardShortcuts.Name,
        assigned: [KeyboardShortcuts.Name: KeyboardShortcuts.Shortcut]
    ) -> KeyboardShortcuts.Name? {
        ShortcutConflicts.owner(of: shortcut, besides: name, workflows: workflows) { assigned[$0] }?.name
    }

    private static func workflow(_ name: String) -> Workflow {
        Workflow(
            id: UUID(), name: name, kind: .custom(instruction: name, enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )
    }
}
