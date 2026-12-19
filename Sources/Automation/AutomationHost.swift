import Foundation

/// The narrow seam between automation entry points (AppIntents, deep links, CLI) and the live app.
/// Implemented by `AppState` in `Sources/App/AppState+Automation.swift` so `Sources/Automation/`
/// never names any symbol declared in `Sources/App/`.
@MainActor
protocol AutomationHost: AnyObject, Sendable {
    func automationSnapshot() -> AutomationSnapshot
    @discardableResult func automationSelectWorkflow(id: UUID) -> Bool
    func automationStartDictation(workflowID: UUID?, holdsPaste: Bool, startedByDeepLink: Bool)
    func automationStopDictation()
    func automationCancelDictation()
    func automationSetHotkeysPaused(_ paused: Bool, reason: PauseReason)
    func automationTransform(text: String, workflowID: UUID) async throws -> String
    func automationOpenSettings()
}
