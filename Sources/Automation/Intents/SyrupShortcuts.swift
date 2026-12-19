import AppIntents

/// Parameterless dictation shortcuts only — workflow names are never donated to the Spotlight or
/// Siri index.
struct SyrupShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleDictationIntent(),
            phrases: [
                "Toggle dictation in \(.applicationName)",
                "Dictate with \(.applicationName)",
            ],
            shortTitle: "Toggle Dictation",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: StartDictationIntent(),
            phrases: [
                "Start dictation in \(.applicationName)",
            ],
            shortTitle: "Start Dictation",
            systemImageName: "mic"
        )
        AppShortcut(
            intent: StopDictationIntent(),
            phrases: [
                "Stop dictation in \(.applicationName)",
            ],
            shortTitle: "Stop Dictation",
            systemImageName: "stop.circle"
        )
        AppShortcut(
            intent: CancelDictationIntent(),
            phrases: [
                "Cancel dictation in \(.applicationName)",
            ],
            shortTitle: "Cancel Dictation",
            systemImageName: "xmark.circle"
        )
    }
}
