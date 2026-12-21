import Foundation

/// The externally visible stage of the pipeline. Only `AppState` changes it.
enum PipelineState: Hashable {
    case idle
    case recording
    case transcribing
    case translating
    case error(String)

    var allowsCancelShortcut: Bool {
        switch self {
        case .recording, .transcribing, .translating:
            true
        case .idle, .error:
            false
        }
    }

    var isError: Bool { if case .error = self { true } else { false } }

    /// No run owns the pipeline, so a new one may start.
    var acceptsNewRun: Bool {
        switch self {
        case .idle, .error: true
        case .recording, .transcribing, .translating: false
        }
    }
}

/// A hotkey, menu, or cancel request.
enum PipelineEvent: Equatable {
    case triggerPressed(workflowID: UUID?)
    case triggerReleased(workflowID: UUID?)
    case dictateAndSendPressed
    case dictateAndSendReleased
    case revisionPressed
    case revisionReleased
    case revisionMenu
    case finishRecording
    case cancel
}

/// What `AppState` does in response to a `PipelineEvent`.
enum PipelineCommand: Equatable {
    case ignore
    case startRun(workflowID: UUID?)
    case startDictateAndSend
    case startRevision
    case latchOrStopRecording
    case stopRecording
    case cancelRun
}

/// The parts of the active run that decide how events apply to it.
struct ActiveRunTraits: Equatable {
    var isRevision: Bool
    var hotkeyMode: HotkeyMode
    var triggerWorkflowID: UUID?
    var deliveryCommitted: Bool
    var isLatched: Bool
    var sendsAfterPaste: Bool = false
    var isFileInput: Bool = false
}

/// Every legal transition for trigger, release, revision, and cancel events, in one pure function.
/// `AppState` performs the returned command; the recording-phase details (minimum hold, release
/// tail) stay in `requestStopRecording`, and async completions move the state forward from there.
enum PipelineTransitions {
    static func command(
        for event: PipelineEvent,
        in state: PipelineState,
        run: ActiveRunTraits?,
        hasLastResult: Bool
    ) -> PipelineCommand {
        switch (event, state) {
        case (.triggerPressed(let workflowID), .idle), (.triggerPressed(let workflowID), .error):
            return .startRun(workflowID: workflowID)
        case (.triggerPressed(let workflowID), .recording):
            guard let run, run.isRevision == false, run.sendsAfterPaste == false, run.triggerWorkflowID == workflowID,
                  run.hotkeyMode == .toggle || (run.hotkeyMode == .hybrid && run.isLatched)
            else { return .ignore }
            return .stopRecording
        case (.triggerPressed, .transcribing), (.triggerPressed, .translating):
            // Once the clipboard and history hold the result, the run finishes its paste and feedback.
            // File transcriptions ignore dictation hotkeys so an accidental press never cancels a long file run.
            return (run?.deliveryCommitted == true || run?.isFileInput == true) ? .ignore : .cancelRun

        case (.triggerReleased(let workflowID), .recording):
            guard let run, run.isRevision == false, run.sendsAfterPaste == false, run.triggerWorkflowID == workflowID else { return .ignore }
            switch run.hotkeyMode {
            case .hold:
                return .stopRecording
            case .hybrid:
                return run.isLatched ? .ignore : .latchOrStopRecording
            case .toggle:
                return .ignore
            }
        case (.triggerReleased, _):
            return .ignore

        case (.dictateAndSendPressed, .idle), (.dictateAndSendPressed, .error):
            return .startDictateAndSend
        case (.dictateAndSendPressed, .recording):
            guard let run, run.isRevision == false, run.sendsAfterPaste,
                  run.hotkeyMode == .toggle || (run.hotkeyMode == .hybrid && run.isLatched)
            else { return .ignore }
            return .stopRecording
        case (.dictateAndSendPressed, .transcribing), (.dictateAndSendPressed, .translating):
            return (run?.deliveryCommitted == true || run?.isFileInput == true) ? .ignore : .cancelRun
        case (.dictateAndSendReleased, .recording):
            guard let run, run.isRevision == false, run.sendsAfterPaste else { return .ignore }
            switch run.hotkeyMode {
            case .hold:
                return .stopRecording
            case .hybrid:
                return run.isLatched ? .ignore : .latchOrStopRecording
            case .toggle:
                return .ignore
            }
        case (.dictateAndSendReleased, _):
            return .ignore

        case (.revisionPressed, .idle), (.revisionPressed, .error),
             (.revisionMenu, .idle), (.revisionMenu, .error):
            return hasLastResult ? .startRevision : .ignore
        case (.revisionPressed, .recording):
            guard let run, run.isRevision,
                  run.hotkeyMode == .toggle || (run.hotkeyMode == .hybrid && run.isLatched)
            else { return .ignore }
            return .stopRecording
        case (.revisionMenu, .recording):
            guard let run, run.isRevision else { return .ignore }
            return .stopRecording
        case (.revisionReleased, .recording):
            guard let run, run.isRevision else { return .ignore }
            switch run.hotkeyMode {
            case .hold:
                return .stopRecording
            case .hybrid:
                return run.isLatched ? .ignore : .latchOrStopRecording
            case .toggle:
                return .ignore
            }
        case (.revisionPressed, _), (.revisionReleased, _), (.revisionMenu, _):
            return .ignore

        case (.finishRecording, .recording):
            return run != nil ? .stopRecording : .ignore
        case (.finishRecording, _):
            return .ignore

        case (.cancel, .idle):
            return .ignore
        case (.cancel, _):
            return run?.deliveryCommitted == true ? .ignore : .cancelRun
        }
    }
}
