import AppKit
import Foundation
import Synchronization
import Testing
@testable import Syrup

@MainActor
struct DeepLinkTests {
    // MARK: - Strict parser allowlist & rejections

    @Test func parserAcceptsValidCommandsCaseInsensitivelyAndAtExactBoundaries() throws {
        let uuid = UUID()
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://workflow?id=\(uuid.uuidString)")))
            == .selectWorkflow(.id(uuid)))
        #expect(DeepLinkParser.parse(try #require(URL(string: "SYRUP://WORKFLOW/?name=%20Polish%20Email%20")))
            == .selectWorkflow(.name("Polish Email")))
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://start")))
            == .dictation(.start, nil))
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://start/?id=\(uuid.uuidString)")))
            == .dictation(.start, .id(uuid)))
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://start?name=Mail")))
            == .dictation(.start, .name("Mail")))
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://toggle")))
            == .dictation(.toggle, nil))
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://toggle?name=Note")))
            == .dictation(.toggle, .name("Note")))
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://stop")))
            == .dictation(.stop, nil))
        #expect(DeepLinkParser.parse(try #require(URL(string: "SyRuP://Cancel/")))
            == .dictation(.cancel, nil))
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://pause")))
            == .setPaused(true, .link))
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://resume")))
            == .setPaused(false, .link))
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://settings")))
            == .openSettings)

        // Exact 200-character name boundary.
        let name200 = String(repeating: "a", count: DeepLinkParser.maximumNameLength)
        let name201 = String(repeating: "a", count: DeepLinkParser.maximumNameLength + 1)
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://workflow?name=\(name200)")))
            == .selectWorkflow(.name(name200)))
        #expect(DeepLinkParser.parse(try #require(URL(string: "syrup://workflow?name=\(name201)"))) == nil)

        // Exact 2048 UTF-8 byte URL boundary (168 * 12-byte percent-encoded emoji + 10 ASCII chars + 22-byte prefix = 2048).
        let emojiEncoded = String(repeating: "%F0%9F%98%80", count: 168)
        let url2048 = try #require(URL(string: "syrup://workflow?name=\(emojiEncoded)" + String(repeating: "a", count: 10)))
        let url2049 = try #require(URL(string: "syrup://workflow?name=\(emojiEncoded)" + String(repeating: "a", count: 11)))
        #expect(url2048.absoluteString.utf8.count == DeepLinkParser.maximumURLLength)
        #expect(url2049.absoluteString.utf8.count == DeepLinkParser.maximumURLLength + 1)
        #expect(DeepLinkParser.parse(url2048) != nil)
        #expect(DeepLinkParser.parse(url2049) == nil)
    }

    @Test func parserRejectsDisallowedSchemesComponentsQueriesControlCharsAndXCallback() throws {
        let uuid = UUID().uuidString
        let rejected = [
            "https://start",
            "syrup:///start",
            "syrup://user@stop",
            "syrup://user:secret@stop",
            "syrup://stop:8080",
            "syrup://stop#frag",
            "syrup://stop/extra",
            "syrup://x-callback-url/start?x-success=other://ok",
            "syrup://stop?",
            "syrup://stop?foo=bar",
            "syrup://cancel?foo=bar",
            "syrup://pause?foo=bar",
            "syrup://resume?foo=bar",
            "syrup://settings?foo=bar",
            "syrup://workflow",
            "syrup://workflow?",
            "syrup://workflow?name",
            "syrup://workflow?name=",
            "syrup://workflow?name=%20%20",
            "syrup://workflow?name=Mail%0AInject",
            "syrup://workflow?name=Mail%09Tab",
            "syrup://workflow?name=Mail%00Null",
            "syrup://workflow?id=not-a-uuid",
            "syrup://workflow?id=\(uuid)&id=\(uuid)",
            "syrup://workflow?id=\(uuid)&name=Mail",
            "syrup://workflow?unknown=Mail",
            "syrup://start?",
            "syrup://start?unknown=1",
            "syrup://toggle?id=\(uuid)&name=Mail",
            "syrup://status",
            "syrup://transform?text=hello",
        ]
        for raw in rejected {
            let url = try #require(URL(string: raw), "Fixture URL should construct: \(raw)")
            #expect(DeepLinkParser.parse(url) == nil, "Expected rejection for \(raw)")
        }
    }

    // MARK: - Runtime buffering, gating & delegate bridge

    @Test func runtimeBuffersNewestParsedCommandForColdLaunchReChecksGateAndDropsSilently() throws {
        let first = FakeAutomationHost.makeWorkflow(name: "Translate", isActive: true)
        let second = FakeAutomationHost.makeWorkflow(name: "Polish", isActive: false)
        let events = Mutex<[AutomationLogEvent]>([])

        try AutomationLog.$sink.withValue({ event in events.withLock { $0.append(event) } }) {
            let runtime = AutomationRuntime(registry: AutomationRegistry())

            // Empty list is a silent no-op.
            runtime.handleIncomingURLs([])
            #expect(events.withLock { $0.isEmpty })

            // Invalid URL logs only a content-free reason.
            runtime.handleIncomingURLs([try #require(URL(string: "syrup://invalid-command"))])
            #expect(events.withLock { $0 } == [.deepLinkRejected])

            // Cold launch: buffers at most 1 newest parsed command and uses only urls.first.
            let url1 = try #require(URL(string: "syrup://workflow?name=Polish"))
            let url2 = try #require(URL(string: "syrup://settings"))
            let ignoredSecondInBatch = try #require(URL(string: "syrup://pause"))
            runtime.handleIncomingURLs([url1])
            runtime.handleIncomingURLs([url2, ignoredSecondInBatch])
            #expect(events.withLock { $0 } == [.deepLinkRejected, .deepLinkQueued, .deepLinkQueued])

            // Gate is OFF at install -> buffered command is dropped silently.
            let gatedHost = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(
                workflows: [first, second],
                activeWorkflowID: first.id,
                access: .none
            ))
            runtime.install(host: gatedHost)
            #expect(gatedHost.openSettingsCallCount == 0)
            #expect(gatedHost.selectedWorkflowIDs.isEmpty)
            #expect(events.withLock { $0.last } == .deepLinkDisabled)

            // Shutdown discards any buffered command before a later install.
            runtime.shutdown()
            runtime.handleIncomingURLs([url2])
            runtime.shutdown()
            let enabledHost = FakeAutomationHost(snapshot: FakeAutomationHost.makeSnapshot(
                workflows: [first, second],
                activeWorkflowID: first.id,
                access: AutomationAccess(deepLinks: true, deepLinksStartDictation: false, commandLine: false)
            ))
            runtime.install(host: enabledHost)
            #expect(enabledHost.openSettingsCallCount == 0)

            // Cold launch with gate ON executes only the newest buffered command, and never replays on reinstall.
            runtime.shutdown()
            runtime.handleIncomingURLs([url1])
            runtime.handleIncomingURLs([url2, ignoredSecondInBatch])
            runtime.install(host: enabledHost)
            runtime.install(host: enabledHost)
            #expect(enabledHost.openSettingsCallCount == 1)
            #expect(enabledHost.selectedWorkflowIDs.isEmpty)
            #expect(enabledHost.pauseCalls.isEmpty)

            // Warm execution failure logs .deepLinkCommandFailed without throwing or notifying.
            runtime.handleIncomingURLs([try #require(URL(string: "syrup://workflow?name=Missing"))])
            #expect(events.withLock { $0.last } == .deepLinkCommandFailed)
        }
    }

    @Test func appDelegateOpenURLsForwardsToSharedRuntime() throws {
        let events = Mutex<[AutomationLogEvent]>([])
        let badURL = try #require(URL(string: "syrup://not-allowed-action"))
        AutomationLog.$sink.withValue({ event in events.withLock { $0.append(event) } }) {
            SyrupAppDelegate().application(NSApplication.shared, open: [badURL])
        }
        #expect(events.withLock { $0 } == [.deepLinkRejected])
    }

    // MARK: - End-to-end AppState deep-link security & cold-launch settings

    @Test func deepLinksProtectActiveHotkeyRunsRespectPauseOwnershipAndDeliverCopyOnly() async throws {
        let suite = testDomainName("DeepLinkAppStateSecurity")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.allowDeepLinks = true
        settings.allowDeepLinksToStartDictation = true
        settings.autoPasteEnabled = true
        settings.hotkeyMode = .toggle
        let second = Workflow(
            id: UUID(),
            name: "Polish",
            kind: .polish(intensity: .standard, tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US",
            translationProvider: nil
        )
        settings.workflowList = WorkflowList(workflows: [settings.activeWorkflow, second])

        let recorder = FakeRecorder()
        let transcriber = FakeTranscriber(.success("link dictation"))
        let transformer = FakeTextTransformer(.success("Link output"))
        let pasteboard = SpyPasteboard()
        let autoPaster = SpyAutoPaster(isTrusted: true)
        let feedback = SpyFeedback()
        let runtime = AutomationRuntime(registry: AutomationRegistry())

        // Cold launch `syrup://settings` before AppState installs.
        runtime.handleIncomingURLs([try #require(URL(string: "syrup://settings"))])

        let state = AppState.fixture(
            settings: settings,
            audioRecorder: recorder,
            transcriber: transcriber,
            transformer: transformer,
            pasteboard: pasteboard,
            feedback: feedback,
            autoPaster: autoPaster,
            automation: runtime
        )
        var settingsOpened = 0
        state.showSettingsWindow = { settingsOpened += 1 }
        #expect(settingsOpened == 1)

        // Start a physical-hotkey run: deep links must NOT stop, toggle, cancel, pause, or switch workflow.
        state.triggerPressed()
        #expect(await eventually { state.pipelineState == .recording && recorder.startCallCount == 1 })
        runtime.handleIncomingURLs([try #require(URL(string: "syrup://stop"))])
        runtime.handleIncomingURLs([try #require(URL(string: "syrup://toggle"))])
        runtime.handleIncomingURLs([try #require(URL(string: "syrup://cancel"))])
        runtime.handleIncomingURLs([try #require(URL(string: "syrup://pause"))])
        runtime.handleIncomingURLs([try #require(URL(string: "syrup://workflow?name=Polish"))])
        #expect(state.pipelineState == .recording)
        #expect(state.isHotkeyPaused == false)
        #expect(settings.activeWorkflow.id != second.id)
        #expect(feedback.errorMessages.isEmpty)

        // Cancel the physical run, then test pause ownership via deep links.
        state.cancelRequested()
        await state.waitForPendingWork()

        state.isHotkeyPaused = true
        runtime.handleIncomingURLs([try #require(URL(string: "syrup://resume"))])
        #expect(state.isHotkeyPaused == true)
        state.isHotkeyPaused = false

        // Link-started run is copy-only (zero auto-paste) and CAN be stopped by syrup://stop.
        runtime.handleIncomingURLs([try #require(URL(string: "syrup://start?name=Polish"))])
        #expect(await eventually { state.pipelineState == .recording && recorder.startCallCount == 2 })
        runtime.handleIncomingURLs([try #require(URL(string: "syrup://stop"))])
        await settleRun(state)
        await state.waitForPendingWork()

        #expect(pasteboard.writes == ["Link output"])
        #expect(autoPaster.pasteCount == 0)
        #expect(feedback.errorMessages.isEmpty)
        await state.prepareForTermination()
    }

    @Test func isolatedTestBundleRegistersIsolatedURLSchemeNeverHijackingProductionScheme() throws {
        let urlTypes = try #require(Bundle.main.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes.isEmpty == false)
        if TestRun.token != "local" {
            #expect(schemes == ["syrup-test-\(TestRun.token)"])
            #expect(schemes.contains("syrup") == false)
        } else {
            #expect(schemes.contains("syrup"))
        }
    }
}
