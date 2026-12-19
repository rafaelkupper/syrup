import AppIntents

struct SwitchWorkflowIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Workflow"
    static let description = IntentDescription("Change Syrup's active workflow.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Workflow")
    var workflow: WorkflowEntity

    init() {}

    init(workflow: WorkflowEntity) {
        self.workflow = workflow
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let host = try AutomationRegistry.live.requireHost()
        _ = try await AutomationCenter.perform(
            .selectWorkflow(.id(workflow.id)),
            source: .intent,
            on: host
        )
        return .result()
    }
}
