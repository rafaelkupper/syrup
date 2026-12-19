import AppIntents

struct StartDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Dictation"
    static let description = IntentDescription(
        "Start dictating with Syrup using the active workflow or a chosen voice workflow."
    )
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Workflow")
    var workflow: WorkflowEntity?

    init() {}

    init(workflow: WorkflowEntity?) {
        self.workflow = workflow
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let host = try AutomationRegistry.live.requireHost()
        _ = try await AutomationCenter.perform(
            .dictation(.start, workflow.map { .id($0.id) }),
            source: .intent,
            on: host
        )
        return .result()
    }
}

struct StopDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Dictation"
    static let description = IntentDescription(
        "Finish the current Syrup dictation and process the recording."
    )
    static let supportedModes: IntentModes = .background

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        let host = try AutomationRegistry.live.requireHost()
        _ = try await AutomationCenter.perform(.dictation(.stop, nil), source: .intent, on: host)
        return .result()
    }
}

struct ToggleDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Dictation"
    static let description = IntentDescription(
        "Start dictating when Syrup is ready, or stop when Syrup is recording."
    )
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Workflow")
    var workflow: WorkflowEntity?

    init() {}

    init(workflow: WorkflowEntity?) {
        self.workflow = workflow
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let host = try AutomationRegistry.live.requireHost()
        _ = try await AutomationCenter.perform(
            .dictation(.toggle, workflow.map { .id($0.id) }),
            source: .intent,
            on: host
        )
        return .result()
    }
}

struct CancelDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Cancel Dictation"
    static let description = IntentDescription(
        "Cancel the active Syrup dictation without writing to the clipboard."
    )
    static let supportedModes: IntentModes = .background

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        let host = try AutomationRegistry.live.requireHost()
        _ = try await AutomationCenter.perform(.dictation(.cancel, nil), source: .intent, on: host)
        return .result()
    }
}
