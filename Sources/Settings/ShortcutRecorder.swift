import KeyboardShortcuts
import SwiftUI

/// A shortcut field that refuses a shortcut another Syrup action already has and puts the previous one
/// back. If two actions shared a shortcut before this check existed, both fields say so.
struct ShortcutRecorder: View {
    let name: KeyboardShortcuts.Name
    let settings: AppSettings
    let onChange: () -> Void

    var body: some View {
        // The library's field keeps the closure it was made with, so another action needs a new field.
        ShortcutField(name: name, settings: settings, onChange: onChange)
            .id(name)
    }
}

private struct ShortcutField: View {
    let name: KeyboardShortcuts.Name
    let settings: AppSettings
    let onChange: () -> Void
    /// What to put back when a new shortcut is refused. The library saves before it reports a change.
    @State private var saved: KeyboardShortcuts.Shortcut?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            KeyboardShortcuts.Recorder(for: name) { recorded($0) }
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 240, alignment: .trailing)
            }
        }
        .onAppear { refresh() }
        .onChange(of: settings.shortcutRevision) { refresh() }
    }

    private func refresh() {
        saved = KeyboardShortcuts.getShortcut(for: name)
        problem = owner(of: saved).map { HotkeySettingsCopy.sharedShortcut(with: $0.title) }
    }

    private func recorded(_ shortcut: KeyboardShortcuts.Shortcut?) {
        if let shortcut, let owner = owner(of: shortcut) {
            KeyboardShortcuts.setShortcut(saved, for: name)
            problem = HotkeySettingsCopy.refusedShortcut(shortcut.description, usedBy: owner.title)
        } else {
            refresh()
            settings.shortcutRevision &+= 1
        }
        // The library no longer listens for the shortcut this field just gave up. Another action may
        // still have it, so every shortcut is attached again. The change handler then detaches the ones
        // that must not be: all of them while paused, and Cancel while nothing runs.
        KeyboardShortcuts.enable(actions.map(\.name))
        onChange()
    }

    private var actions: [ShortcutConflicts.Action] {
        ShortcutConflicts.actions(workflows: settings.workflowList.workflows)
    }

    private func owner(of shortcut: KeyboardShortcuts.Shortcut?) -> ShortcutConflicts.Action? {
        ShortcutConflicts.owner(of: shortcut, besides: name, workflows: settings.workflowList.workflows)
    }
}
