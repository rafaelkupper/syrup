import Foundation

/// Ownership reasons that keep global hotkeys paused. `AppState.isHotkeyPaused` is true while at
/// least one reason is active, so turning a Focus filter or deep-link pause off cannot clear a
/// manual pause.
enum PauseReason: String, Hashable, Sendable, CaseIterable, Codable {
    case manual
    case focus
    case link
}

enum AutomationWorkflowInput: String, Equatable, Hashable, Sendable, Codable {
    case voice
    case selection
}

/// Safe public projection of a workflow for automation surfaces (AppIntents, CLI, deep links).
/// Never exposes prompts, corrections, endpoint URLs, or API keys.
struct AutomationWorkflow: Identifiable, Equatable, Hashable, Sendable, Codable {
    let id: UUID
    let name: String
    let input: AutomationWorkflowInput
    let readsSelection: Bool
    let isTranscribeOnly: Bool
    let isActive: Bool

    var detail: String {
        input == .voice ? "Voice" : "Selected text"
    }
}

enum AutomationPhase: String, Equatable, Hashable, Sendable, Codable {
    case idle
    case recording
    case transcribing
    case translating
    case error

    var acceptsNewRun: Bool {
        self == .idle || self == .error
    }
}

/// Machine-local opt-in gates for external automation entry points.
struct AutomationAccess: Equatable, Sendable {
    let deepLinks: Bool
    let deepLinksStartDictation: Bool
    let commandLine: Bool

    static let none = AutomationAccess(deepLinks: false, deepLinksStartDictation: false, commandLine: false)
}

/// Live state snapshot read once at the start of each automation command.
struct AutomationSnapshot: Equatable, Sendable {
    let phase: AutomationPhase
    let isPaused: Bool
    let pauseReasons: Set<PauseReason>
    let activeWorkflowID: UUID
    let activeWorkflowName: String
    let workflows: [AutomationWorkflow]
    let isPastingLast: Bool
    let hasNewerWorkflowBlob: Bool
    let activeRunStartedByDeepLink: Bool
    let activeRunDeliveryCommitted: Bool
    let access: AutomationAccess
}

enum AutomationSource: String, Equatable, Sendable {
    case intent
    case deepLink
    case commandLine
}

enum AutomationWorkflowReference: Equatable, Hashable, Sendable {
    case id(UUID)
    case name(String)
}

enum AutomationDictationAction: String, Equatable, Sendable {
    case start
    case stop
    case toggle
    case cancel
}

enum AutomationCommand: Equatable, Sendable {
    case status
    case listWorkflows
    case selectWorkflow(AutomationWorkflowReference)
    case dictation(AutomationDictationAction, AutomationWorkflowReference?)
    case setPaused(Bool, PauseReason)
    case transform(text: String, workflow: AutomationWorkflowReference?)
    case openSettings
}

enum AutomationOutcome: Equatable, Sendable {
    case ok
    case status(AutomationSnapshot)
    case workflows([AutomationWorkflow])
    case selectedWorkflow(AutomationWorkflow)
    case transformed(String)
}

/// Fixed error categories for side-channel text transformations. Messages are static strings so
/// custom provider endpoint hostnames, file paths, and user content never leak across automation
/// boundaries.
enum AutomationTransformFailure: String, Equatable, Sendable {
    case notConfigured = "provider_not_configured"
    case missingProfile = "missing_provider_profile"
    case cannotConnect = "cannot_connect"
    case timedOut = "timed_out"
    case apiKeyRejected = "api_key_rejected"
    case rateLimited = "rate_limited"
    case providerError = "provider_error"
    case emptyResponse = "empty_response"
    case filtered = "response_filtered"
    case tooLarge = "response_too_large"
    case cliUnavailable = "cli_unavailable"
    case onDeviceUnavailable = "on_device_unavailable"
    case contextExceeded = "context_exceeded"
    case cancelled = "cancelled"
    case failed = "transform_failed"

    var message: String {
        switch self {
        case .notConfigured:
            "The translation provider is not configured."
        case .missingProfile:
            "This workflow's provider profile is missing."
        case .cannotConnect:
            "Could not connect to the configured provider."
        case .timedOut:
            "The transformation timed out."
        case .apiKeyRejected:
            "The configured API key was rejected."
        case .rateLimited:
            "The provider rate-limited this request."
        case .providerError:
            "The provider returned an error."
        case .emptyResponse:
            "The provider returned no text."
        case .filtered:
            "The provider declined this content."
        case .tooLarge:
            "The provider response was too large."
        case .cliUnavailable:
            "The configured command-line provider is unavailable."
        case .onDeviceUnavailable:
            "Apple Intelligence is not available on this Mac."
        case .contextExceeded:
            "The input is too long for the on-device model."
        case .cancelled:
            "The transformation was canceled."
        case .failed:
            "The transformation failed."
        }
    }
}

enum AutomationError: Error, Equatable, Sendable, LocalizedError {
    case unavailable
    case disabled
    case paused
    case busy
    case alreadyDelivered
    case protectedRun
    case readsSelection
    case workflowNotFound
    case ambiguousWorkflow
    case workflowListProtected
    case emptyText
    case textTooLong
    case noTextTransformation
    case transformFailed(AutomationTransformFailure)

    var code: String {
        switch self {
        case .unavailable: "unavailable"
        case .disabled: "disabled"
        case .paused: "paused"
        case .busy: "busy"
        case .alreadyDelivered: "already_delivered"
        case .protectedRun: "protected_run"
        case .readsSelection: "reads_selection"
        case .workflowNotFound: "workflow_not_found"
        case .ambiguousWorkflow: "ambiguous_workflow"
        case .workflowListProtected: "workflow_list_protected"
        case .emptyText: "empty_text"
        case .textTooLong: "text_too_long"
        case .noTextTransformation: "no_text_transformation"
        case .transformFailed(let failure): failure.rawValue
        }
    }

    var message: String {
        switch self {
        case .unavailable:
            "Syrup is not ready yet."
        case .disabled:
            "This automation feature is turned off in Syrup Settings."
        case .paused:
            "Syrup shortcuts are paused."
        case .busy:
            "Syrup is busy with another action."
        case .alreadyDelivered:
            "The result was already delivered and can no longer be canceled."
        case .protectedRun:
            "Deep links cannot stop or cancel a dictation started with a shortcut."
        case .readsSelection:
            "Workflows that read selected text cannot run through automation."
        case .workflowNotFound:
            "That workflow was not found."
        case .ambiguousWorkflow:
            "More than one workflow has that name."
        case .workflowListProtected:
            "Workflows cannot be changed because they were saved by a newer version of Syrup."
        case .emptyText:
            "Enter text to transform."
        case .textTooLong:
            "Text must be 20,000 characters or fewer."
        case .noTextTransformation:
            "Transcribe workflows do not transform text."
        case .transformFailed(let failure):
            failure.message
        }
    }

    var errorDescription: String? {
        message
    }
}
