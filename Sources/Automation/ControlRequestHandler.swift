import Foundation

/// Translates `ControlRequest` frames into `AutomationCenter` calls and maps outcomes/errors to
/// deterministic `ControlResponse` payloads.
enum ControlRequestHandler {
    @MainActor
    static func handle(
        _ request: ControlRequest,
        on host: any AutomationHost
    ) async -> ControlResponse {
        guard request.version == ControlWire.version else {
            return .failure(code: "protocol_error", message: "Unsupported control protocol version.")
        }
        guard let command = mapCommand(request) else {
            return .failure(code: "usage", message: "Invalid control request parameters.")
        }
        do {
            let outcome = try await AutomationCenter.perform(command, source: .commandLine, on: host)
            return mapOutcome(outcome)
        } catch {
            AutomationLog.record(.controlRequestFailed)
            return .failure(code: error.code, message: error.message)
        }
    }

    static func mapCommand(_ request: ControlRequest) -> AutomationCommand? {
        switch request.action {
        case .status:
            return .status
        case .workflows:
            return .listWorkflows
        case .switch:
            guard let raw = request.workflow,
                  let reference = parseWorkflowReference(raw) else { return nil }
            return .selectWorkflow(reference)
        case .start:
            let reference = request.workflow.flatMap(parseWorkflowReference)
            if request.workflow != nil, reference == nil { return nil }
            return .dictation(.start, reference)
        case .stop:
            return .dictation(.stop, nil)
        case .toggle:
            let reference = request.workflow.flatMap(parseWorkflowReference)
            if request.workflow != nil, reference == nil { return nil }
            return .dictation(.toggle, reference)
        case .cancel:
            return .dictation(.cancel, nil)
        case .pause:
            return .setPaused(true, .manual)
        case .resume:
            return .setPaused(false, .manual)
        case .transform:
            guard let text = request.text else { return nil }
            let reference = request.workflow.flatMap(parseWorkflowReference)
            if request.workflow != nil, reference == nil { return nil }
            return .transform(text: text, workflow: reference)
        case .settings:
            return .openSettings
        }
    }

    private static func parseWorkflowReference(_ raw: String) -> AutomationWorkflowReference? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        if let id = UUID(uuidString: trimmed) {
            return .id(id)
        }
        return .name(trimmed)
    }

    private static func mapOutcome(_ outcome: AutomationOutcome) -> ControlResponse {
        switch outcome {
        case .ok:
            return .success
        case .status(let snapshot):
            return .status(ControlStatusPayload(
                phase: snapshot.phase.rawValue,
                paused: snapshot.isPaused,
                pauseReasons: snapshot.pauseReasons.map(\.rawValue).sorted(),
                activeWorkflowID: snapshot.activeWorkflowID.uuidString,
                activeWorkflowName: snapshot.activeWorkflowName
            ))
        case .workflows(let workflows):
            return .workflows(workflows.map(summary))
        case .selectedWorkflow(let workflow):
            return .workflow(summary(workflow))
        case .transformed(let text):
            return .transformed(text)
        }
    }

    private static func summary(_ workflow: AutomationWorkflow) -> ControlWorkflowSummary {
        ControlWorkflowSummary(
            id: workflow.id.uuidString,
            name: workflow.name,
            input: workflow.input.rawValue,
            active: workflow.isActive,
            readsSelection: workflow.readsSelection,
            transcribeOnly: workflow.isTranscribeOnly
        )
    }
}
