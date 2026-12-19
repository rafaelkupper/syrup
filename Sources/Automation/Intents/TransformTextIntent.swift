import AppIntents

struct TransformTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Transform Text"
    static let description = IntentDescription(
        "Transform the provided text with a Syrup workflow without touching the clipboard or history."
    )
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Text")
    var text: String

    @Parameter(title: "Workflow")
    var workflow: WorkflowEntity?

    init() {}

    init(text: String, workflow: WorkflowEntity? = nil) {
        self.text = text
        self.workflow = workflow
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let host = try AutomationRegistry.live.requireHost()
        let outcome = try await AutomationCenter.perform(
            .transform(text: text, workflow: workflow.map { .id($0.id) }),
            source: .intent,
            on: host
        )
        guard case .transformed(let output) = outcome else {
            throw AutomationError.transformFailed(.failed)
        }
        return .result(value: output)
    }
}
