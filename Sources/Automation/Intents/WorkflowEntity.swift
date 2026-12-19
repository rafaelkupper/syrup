import AppIntents
import Foundation

/// Safe Shortcuts/Spotlight entity for a Syrup workflow. Exposes only its identifier, name, and
/// input kind — never instructions, corrections, endpoint URLs, or secrets.
struct WorkflowEntity: AppEntity, Equatable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Workflow")
    static let defaultQuery = WorkflowEntityQuery()

    let id: UUID
    let name: String
    let detail: String

    init(id: UUID, name: String, detail: String) {
        self.id = id
        self.name = name
        self.detail = detail
    }

    init(workflow: AutomationWorkflow) {
        self.id = workflow.id
        self.name = workflow.name
        self.detail = workflow.detail
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(detail)")
    }
}

struct WorkflowEntityQuery: EntityStringQuery {
    @MainActor
    private func allWorkflows() -> [AutomationWorkflow] {
        AutomationRegistry.live.currentHost()?.automationSnapshot().workflows ?? []
    }

    func entities(for identifiers: [UUID]) async throws -> [WorkflowEntity] {
        let byID = Dictionary(uniqueKeysWithValues: await allWorkflows().map { ($0.id, $0) })
        return identifiers.compactMap { byID[$0].map(WorkflowEntity.init(workflow:)) }
    }

    func entities(matching string: String) async throws -> [WorkflowEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let workflows = await allWorkflows()
        guard query.isEmpty == false else {
            return workflows.map(WorkflowEntity.init(workflow:))
        }
        return workflows
            .filter { $0.name.localizedCaseInsensitiveContains(query) }
            .map(WorkflowEntity.init(workflow:))
    }

    func suggestedEntities() async throws -> [WorkflowEntity] {
        await allWorkflows().map(WorkflowEntity.init(workflow:))
    }

    func defaultResult() async -> WorkflowEntity? {
        await allWorkflows().first(where: \.isActive).map(WorkflowEntity.init(workflow:))
    }
}
