import AppIntents
import Foundation
import Testing
@testable import Syrup

@MainActor
struct AppIntentsTests {
    @Test func allIntentsPinSupportedModesToBackground() {
        #expect(StartDictationIntent.supportedModes == .background)
        #expect(StopDictationIntent.supportedModes == .background)
        #expect(ToggleDictationIntent.supportedModes == .background)
        #expect(CancelDictationIntent.supportedModes == .background)
        #expect(SwitchWorkflowIntent.supportedModes == .background)
        #expect(SetHotkeysPausedIntent.supportedModes == .background)
        #expect(TransformTextIntent.supportedModes == .background)
        #expect(SyrupFocusFilter.supportedModes == .background)
    }

    @Test func workflowEntityQueryPreservesIdentifierOrderMatchesCaseInsensitivelyAndReturnsActiveDefault() async throws {
        let first = FakeAutomationHost.makeWorkflow(name: "Translate", input: .voice, isActive: false)
        let second = FakeAutomationHost.makeWorkflow(name: "Polish Email", input: .voice, isActive: true)
        let third = FakeAutomationHost.makeWorkflow(name: "Summarize Selection", input: .selection, readsSelection: true, isActive: false)
        let host = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(
            workflows: [first, second, third],
            activeWorkflowID: second.id
        ))
        let query = WorkflowEntityQuery()

        // Without any registered host, query safely returns empty/nil.
        #expect(try await query.suggestedEntities().isEmpty)
        #expect(await query.defaultResult() == nil)

        try await AutomationScope.$host.withValue(host) {
            let suggested = try await query.suggestedEntities()
            #expect(suggested.map(\.id) == [first.id, second.id, third.id])
            #expect(suggested[0].detail == "Voice")
            #expect(suggested[2].detail == "Selected text")

            // entities(for:) preserves requested order and skips unknown UUIDs.
            let ordered = try await query.entities(for: [third.id, UUID(), first.id])
            #expect(ordered.map(\.id) == [third.id, first.id])

            // entities(matching:) returns all for blank query and filters case-insensitively otherwise.
            #expect(try await query.entities(matching: "   ").map(\.id) == [first.id, second.id, third.id])
            #expect(try await query.entities(matching: "email").map(\.id) == [second.id])

            let defaultEntity = await query.defaultResult()
            #expect(defaultEntity?.id == second.id)
            #expect(defaultEntity?.name == "Polish Email")
        }
    }

    @Test func dictationSwitchPauseTransformAndFocusFilterIntentsRouteThroughAutomationCenter() async throws {
        let active = FakeAutomationHost.makeWorkflow(name: "Translate", isActive: true)
        let mail = FakeAutomationHost.makeWorkflow(name: "Mail", isActive: false)
        let host = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(
            phase: .idle,
            workflows: [active, mail],
            activeWorkflowID: active.id
        ))
        let mailEntity = WorkflowEntity(workflow: mail)
        #expect(String(localized: mailEntity.displayRepresentation.title) == "Mail")
        #expect(mailEntity.displayRepresentation.subtitle.map { String(localized: $0) } == "Voice")

        try await AutomationScope.$host.withValue(host) {
            _ = try await StartDictationIntent(workflow: nil).perform()
            _ = try await StartDictationIntent(workflow: mailEntity).perform()
            #expect(host.startCalls == [
                .init(workflowID: nil, holdsPaste: false, startedByDeepLink: false),
                .init(workflowID: mail.id, holdsPaste: false, startedByDeepLink: false),
            ])

            _ = try await ToggleDictationIntent(workflow: nil).perform()
            _ = try await ToggleDictationIntent(workflow: mailEntity).perform()
            #expect(host.startCalls.count == 4)
            #expect(host.startCalls.last == .init(workflowID: mail.id, holdsPaste: false, startedByDeepLink: false))

            host.snapshot = FakeAutomationHost.makeSnapshot(
                phase: .recording,
                workflows: [active, mail],
                activeWorkflowID: active.id
            )
            _ = try await StopDictationIntent().perform()
            _ = try await ToggleDictationIntent(workflow: mailEntity).perform()
            _ = try await CancelDictationIntent().perform()
            #expect(host.stopCallCount == 2)
            #expect(host.cancelCallCount == 1)

            host.snapshot = FakeAutomationHost.makeSnapshot(
                phase: .idle,
                workflows: [active, mail],
                activeWorkflowID: active.id
            )
            _ = try await SwitchWorkflowIntent(workflow: mailEntity).perform()
            #expect(host.selectedWorkflowIDs == [mail.id])

            _ = try await SetHotkeysPausedIntent(paused: true).perform()
            _ = try await SetHotkeysPausedIntent(paused: false).perform()

            let defaultFilter = SyrupFocusFilter()
            #expect(defaultFilter.pausesShortcuts == false)
            #expect(defaultFilter.displayRepresentation.subtitle == "Keep shortcuts active")
            let pausingFilter = SyrupFocusFilter(pausesShortcuts: true)
            #expect(pausingFilter.displayRepresentation.subtitle == "Pause shortcuts")
            _ = try await pausingFilter.perform()
            _ = try await defaultFilter.perform()

            #expect(host.pauseCalls == [
                .init(paused: true, reason: .manual),
                .init(paused: false, reason: .manual),
                .init(paused: true, reason: .focus),
                .init(paused: false, reason: .focus),
            ])

            let transformedDefault = try await TransformTextIntent(text: "  hello  ", workflow: nil).perform()
            #expect(transformedDefault.value == "transformed:hello")
            let transformedExplicit = try await TransformTextIntent(text: "world", workflow: mailEntity).perform()
            #expect(transformedExplicit.value == "transformed:world")
            #expect(host.transformCalls == [
                .init(text: "hello", workflowID: active.id),
                .init(text: "world", workflowID: mail.id),
            ])
        }

        // Without a host, intents fail with .unavailable.
        await #expect(throws: AutomationError.unavailable) {
            _ = try await StopDictationIntent().perform()
        }
    }

    @Test func appShortcutsDonateOnlyParameterlessDictationActions() {
        let shortcuts = SyrupShortcuts.appShortcuts
        #expect(shortcuts.count == 4)
    }

    @Test func automationRuntimeInstallsWithAppStateAndUnregistersOnTermination() async throws {
        let suite = testDomainName("AutomationRuntimeLifecycle")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = AutomationRegistry()
        let runtime = AutomationRuntime(registry: registry)
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let state = AppState.fixture(settings: settings, automation: runtime)

        #expect(registry.currentHost() === state)
        await state.prepareForTermination()
        #expect(registry.currentHost() == nil)
        // Shutdown cleared runtime's host reference, so a second shutdown cannot unregister a later registration.
        registry.register(state)
        runtime.shutdown()
        #expect(registry.currentHost() === state)
        registry.unregister(state)
    }

    @Test nonisolated func appIntentsIsImportedOnlyInsideSourcesAutomationIntents() throws {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourcesDir = root.appending(path: "Sources", directoryHint: .isDirectory)
        let allowedDir = sourcesDir.appending(path: "Automation/Intents", directoryHint: .isDirectory).standardizedFileURL.path
        let enumerator = try #require(FileManager.default.enumerator(
            at: sourcesDir,
            includingPropertiesForKeys: nil
        ))
        let pattern = try NSRegularExpression(pattern: #"(?m)^\s*(?:@[A-Za-z_]+\s+)*import\s+(?:(?:struct|class|enum|protocol|typealias|func|var|let)\s+)?AppIntents(?:\b|\.)"#)

        var intentImportFiles: [String] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            let range = NSRange(contents.startIndex..., in: contents)
            if pattern.firstMatch(in: contents, range: range) != nil {
                let path = fileURL.standardizedFileURL.path
                intentImportFiles.append(path)
                #expect(path.hasPrefix(allowedDir + "/"), "Unexpected AppIntents import in \(path)")
            }
        }
        #expect(intentImportFiles.isEmpty == false)
    }
}
