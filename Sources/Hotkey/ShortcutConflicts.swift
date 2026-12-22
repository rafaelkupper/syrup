import KeyboardShortcuts

/// Keeps each shortcut on one Syrup action. Pressing a shared shortcut would run both actions, and the
/// shortcut library stops listening for a key as soon as one action gives it up, even if another still
/// has it.
enum ShortcutConflicts {
    struct Action {
        let name: KeyboardShortcuts.Name
        /// How a sentence names it, as in "⌥P is already used by Dictate."
        let title: String
    }

    /// Everything a shortcut can run. A deleted workflow's shortcut can stay in storage, so only the
    /// workflows passed in count.
    static func actions(workflows: [Workflow]) -> [Action] {
        [
            Action(name: .dictate, title: "Dictate"),
            Action(name: .dictateAndSend, title: "Dictate & Send"),
            Action(name: .revise, title: "Revise last result"),
            Action(name: .pasteLast, title: "Paste last result"),
            Action(name: .switchWorkflow, title: "Switch default workflow"),
            Action(name: .cancelDictation, title: "Cancel"),
        ] + workflows.map { Action(name: .dictateWorkflow($0.id), title: "the workflow “\($0.name)”") }
    }

    /// The other action that already has `shortcut`, or nil when `name` can have it.
    static func owner(
        of shortcut: KeyboardShortcuts.Shortcut?,
        besides name: KeyboardShortcuts.Name,
        workflows: [Workflow],
        reading: (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? = KeyboardShortcuts.getShortcut(for:)
    ) -> Action? {
        guard let shortcut else { return nil }
        return actions(workflows: workflows).first { $0.name != name && reading($0.name) == shortcut }
    }
}
