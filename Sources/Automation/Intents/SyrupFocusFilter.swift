import AppIntents

/// Pauses Syrup's global shortcuts during a Focus using the `.focus` pause reason, so ending Focus
/// never clears a manual pause.
struct SyrupFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Set Syrup Focus Filter"
    static let description = IntentDescription(
        "Optionally pause Syrup's global keyboard shortcuts during this Focus."
    )
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Pause Shortcuts", default: false)
    var pausesShortcuts: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "Syrup",
            subtitle: pausesShortcuts ? "Pause shortcuts" : "Keep shortcuts active"
        )
    }

    init() {}

    init(pausesShortcuts: Bool) {
        self.pausesShortcuts = pausesShortcuts
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let host = try AutomationRegistry.live.requireHost()
        _ = try await AutomationCenter.perform(
            .setPaused(pausesShortcuts, .focus),
            source: .intent,
            on: host
        )
        return .result()
    }
}
