import Foundation
import SwiftUI
import Testing
@testable import Syrup

@MainActor
struct WorkflowReorderTests {
    @Test func moveWorkflowsMatchesSwiftUIArrayMoveExhaustivelyForFourWorkflows() {
        let initial = ["A", "B", "C", "D"].map { name in
            makeWorkflow(name)
        }
        let ids = initial.map(\.id)

        // All 16 subsets of 0..<4 across all 5 destinations 0...4 (80 cases)
        for mask in 0..<16 {
            var offsets = IndexSet()
            for index in 0..<4 where (mask & (1 << index)) != 0 {
                offsets.insert(index)
            }
            for destination in 0...4 {
                var list = WorkflowList(workflows: initial, activeWorkflowID: initial[1].id)
                list.moveWorkflows(fromOffsets: offsets, toOffset: destination)

                var expected = ids
                expected.move(fromOffsets: offsets, toOffset: destination)

                #expect(
                    list.workflows.map(\.id) == expected,
                    "Mismatch for offsets=\(Array(offsets)), destination=\(destination)"
                )
                #expect(list.activeWorkflowID == initial[1].id)
            }
        }
    }

    @Test func moveWorkflowsIgnoresEmptyAndOutOfBoundsArguments() {
        let initial = ["A", "B", "C", "D"].map { makeWorkflow($0) }
        let expectedIDs = initial.map(\.id)

        let invalidInputs: [(IndexSet, Int)] = [
            (IndexSet(), 0),
            (IndexSet(), 2),
            (IndexSet(integer: 4), 0),
            (IndexSet([0, 4]), 2),
            (IndexSet([1, 99]), 0),
            (IndexSet(integer: 0), -1),
            (IndexSet(integer: 0), 5),
            (IndexSet([0, 1]), 10),
        ]

        for (source, destination) in invalidInputs {
            var list = WorkflowList(workflows: initial, activeWorkflowID: initial[2].id)
            list.moveWorkflows(fromOffsets: source, toOffset: destination)
            #expect(list.workflows.map(\.id) == expectedIDs)
            #expect(list.activeWorkflowID == initial[2].id)
        }
    }

    @Test func appSettingsMoveWorkflowsPersistsOrderAndPreservesActiveRoutingAndOverrides() throws {
        let suite = testDomainName("WorkflowReorderPersist")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let a = makeWorkflow("A", override: .inherit)
        let b = makeWorkflow("B", override: .paste)
        let c = makeWorkflow("C", override: .copyOnly)
        let routing = ["com.example.mail": b.id, "com.example.notes": c.id]

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.workflowList = WorkflowList(workflows: [a, b, c], activeWorkflowID: b.id, appRouting: routing)

        settings.moveWorkflows(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(settings.workflowList.workflows.map(\.id) == [c.id, a.id, b.id])
        #expect(settings.activeWorkflow.id == b.id)
        #expect(settings.workflowList.appRouting == routing)
        #expect(settings.workflow(id: a.id).deliveryOverride == .inherit)
        #expect(settings.workflow(id: b.id).deliveryOverride == .paste)
        #expect(settings.workflow(id: c.id).deliveryOverride == .copyOnly)

        let reloaded = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(reloaded.workflowList.workflows.map(\.id) == [c.id, a.id, b.id])
        #expect(reloaded.activeWorkflow.id == b.id)
        #expect(reloaded.workflowList.appRouting == routing)
        #expect(reloaded.workflow(id: a.id).deliveryOverride == .inherit)
        #expect(reloaded.workflow(id: b.id).deliveryOverride == .paste)
        #expect(reloaded.workflow(id: c.id).deliveryOverride == .copyOnly)
    }

    @Test func appSettingsNoOpMovePreservesExactStoredJSONBytesAndFutureVersionBlob() throws {
        let suite = testDomainName("WorkflowReorderNoOpBytes")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let a = makeWorkflow("A", override: .inherit)
        let b = makeWorkflow("B", override: .paste)
        let list = WorkflowList(workflows: [a, b], activeWorkflowID: a.id)

        // Encode with prettyPrinted so any rewrite through AppSettings' compact JSONEncoder would change bytes
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let prettyBlob = try encoder.encode(list)
        defaults.set(prettyBlob, forKey: "workflowListV3")

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(settings.workflowList == list)

        // No-op drops and invalid moves must not rewrite the stored blob
        settings.moveWorkflows(fromOffsets: IndexSet(integer: 0), toOffset: 0)
        settings.moveWorkflows(fromOffsets: IndexSet(integer: 0), toOffset: 1)
        settings.moveWorkflows(fromOffsets: IndexSet(integer: 1), toOffset: 1)
        settings.moveWorkflows(fromOffsets: IndexSet(integer: 1), toOffset: 2)
        settings.moveWorkflows(fromOffsets: IndexSet(), toOffset: 0)
        settings.moveWorkflows(fromOffsets: IndexSet(integer: 5), toOffset: 0)
        settings.moveWorkflows(fromOffsets: IndexSet(integer: 0), toOffset: -1)
        #expect(defaults.data(forKey: "workflowListV3") == prettyBlob)

        // A real move does persist
        settings.moveWorkflows(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(settings.workflowList.workflows.map(\.id) == [b.id, a.id])
        #expect(defaults.data(forKey: "workflowListV3") != prettyBlob)

        // Version-99 future blob stays byte-for-byte untouched across moveWorkflows too
        defaults.removePersistentDomain(forName: suite)
        let futureBlob = Data(#"{"version":99,"workflows":[{"kind":{"unknown":{}}}]}"#.utf8)
        defaults.set(futureBlob, forKey: "workflowListV3")
        let futureSettings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        futureSettings.addWorkflow(from: WorkflowTemplate.templates()[1])
        futureSettings.moveWorkflows(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(defaults.data(forKey: "workflowListV3") == futureBlob)
    }

    private func makeWorkflow(_ name: String, override: WorkflowDeliveryOverride = .inherit) -> Workflow {
        Workflow(
            id: UUID(),
            name: name,
            kind: .custom(instruction: name, enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            deliveryOverride: override
        )
    }
}
