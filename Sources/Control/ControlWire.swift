import Foundation

/// Wire protocol shared by the running Syrup app and the embedded `syrup` CLI helper.
/// Compiled into both `Syrup` and `SyrupCLI`; depends on Foundation only.
enum ControlWire {
    static let version = 1
    static let maximumFrameBytes = 1_048_576

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    static func exitCode(forErrorCode code: String) -> ControlExitCode {
        switch code {
        case "paused", "busy", "reads_selection", "already_delivered",
             "protected_run", "workflow_list_protected", "no_text_transformation":
            .refused
        case "empty_text", "text_too_long", "usage":
            .usage
        case "disabled", "unavailable", "unreachable":
            .unreachable
        case "workflow_not_found", "ambiguous_workflow":
            .workflowLookup
        case "provider_not_configured", "missing_provider_profile", "cannot_connect",
             "timed_out", "api_key_rejected", "rate_limited", "provider_error",
             "empty_response", "response_filtered", "response_too_large",
             "cli_unavailable", "on_device_unavailable", "context_exceeded",
             "cancelled", "transform_failed":
            .transformFailed
        default:
            .protocolError
        }
    }
}

enum ControlExitCode: Int32, Equatable, Sendable {
    case ok = 0
    case refused = 1
    case usage = 2
    case unreachable = 3
    case workflowLookup = 4
    case transformFailed = 5
    case protocolError = 6
}

enum ControlAction: String, Codable, Equatable, Sendable {
    case status
    case workflows
    case `switch`
    case start
    case stop
    case toggle
    case cancel
    case pause
    case resume
    case transform
    case settings
}

struct ControlRequest: Codable, Equatable, Sendable {
    let version: Int
    let action: ControlAction
    let workflow: String?
    let text: String?

    init(
        version: Int = ControlWire.version,
        action: ControlAction,
        workflow: String? = nil,
        text: String? = nil
    ) {
        self.version = version
        self.action = action
        self.workflow = workflow
        self.text = text
    }
}

struct ControlWorkflowSummary: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let input: String
    let active: Bool
    let readsSelection: Bool
    let transcribeOnly: Bool
}

struct ControlStatusPayload: Codable, Equatable, Sendable {
    let phase: String
    let paused: Bool
    let pauseReasons: [String]
    let activeWorkflowID: String
    let activeWorkflowName: String
}

struct ControlErrorPayload: Codable, Equatable, Sendable {
    let code: String
    let message: String
}

struct ControlResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let status: ControlStatusPayload?
    let workflows: [ControlWorkflowSummary]?
    let workflow: ControlWorkflowSummary?
    let text: String?
    let error: ControlErrorPayload?

    static let success = ControlResponse(
        ok: true,
        status: nil,
        workflows: nil,
        workflow: nil,
        text: nil,
        error: nil
    )

    static func status(_ payload: ControlStatusPayload) -> ControlResponse {
        ControlResponse(ok: true, status: payload, workflows: nil, workflow: nil, text: nil, error: nil)
    }

    static func workflows(_ list: [ControlWorkflowSummary]) -> ControlResponse {
        ControlResponse(ok: true, status: nil, workflows: list, workflow: nil, text: nil, error: nil)
    }

    static func workflow(_ summary: ControlWorkflowSummary) -> ControlResponse {
        ControlResponse(ok: true, status: nil, workflows: nil, workflow: summary, text: nil, error: nil)
    }

    static func transformed(_ text: String) -> ControlResponse {
        ControlResponse(ok: true, status: nil, workflows: nil, workflow: nil, text: text, error: nil)
    }

    static func failure(code: String, message: String) -> ControlResponse {
        ControlResponse(
            ok: false,
            status: nil,
            workflows: nil,
            workflow: nil,
            text: nil,
            error: ControlErrorPayload(code: code, message: message)
        )
    }
}
