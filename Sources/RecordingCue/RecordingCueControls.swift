import Foundation

/// Actions available on the optional interactive recording cue.
enum RecordingCueAction: Equatable, Sendable {
    case finish
    case cancel
}

/// Which interactive controls the recording cue may expose for the current run stage.
enum RecordingCueControls: Equatable, Sendable {
    case none
    case finishAndCancel
    case cancelOnly

    var allowsFinish: Bool { self == .finishAndCancel }
    var allowsCancel: Bool { self != .none }
    var acceptsMouseEvents: Bool { self != .none }

    /// Pure eligibility policy from projected run state.
    static func resolve(
        showRecordingCue: Bool,
        interactiveRecordingCue: Bool,
        phase: RecordingCuePhase,
        isCapturingOrTail: Bool,
        isStoppingOrProcessing: Bool,
        hasFailure: Bool,
        deliveryCommitted: Bool
    ) -> Self {
        guard showRecordingCue,
              interactiveRecordingCue,
              hasFailure == false,
              deliveryCommitted == false
        else {
            return .none
        }

        switch phase {
        case .recording:
            if isCapturingOrTail {
                return .finishAndCancel
            }
            if isStoppingOrProcessing {
                return .cancelOnly
            }
            return .none
        case .processing:
            return isStoppingOrProcessing ? .cancelOnly : .none
        case .hidden, .success, .error:
            return .none
        }
    }
}

/// Run-scoped interactive binding passed from `AppState` to `RecordingCuePresenting`.
@MainActor
struct RecordingCueInteraction {
    let runID: UUID
    let controls: RecordingCueControls
    let onPressBegan: @MainActor () -> Void
    let onAction: @MainActor (RecordingCueAction) -> Void
}
