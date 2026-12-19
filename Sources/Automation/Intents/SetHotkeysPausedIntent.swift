import AppIntents

struct SetHotkeysPausedIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Shortcuts Paused"
    static let description = IntentDescription("Pause or resume Syrup's global keyboard shortcuts.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Paused")
    var paused: Bool

    init() {}

    init(paused: Bool) {
        self.paused = paused
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let host = try AutomationRegistry.live.requireHost()
        _ = try await AutomationCenter.perform(.setPaused(paused, .manual), source: .intent, on: host)
        return .result()
    }
}
