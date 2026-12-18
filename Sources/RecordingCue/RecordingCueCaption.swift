import Foundation

/// Pure caption selection for the floating recording cue.
enum RecordingCueCaption {
    static let cancelConfirmation = "Press Esc again to cancel"
    static let longRecordingEscHint = "Esc twice to cancel"
    static let escHint = "esc to cancel"
    static let outputPreview = "Writing result"
    static let escHintDelay: TimeInterval = 5
    static let doubleEscThreshold: TimeInterval = 30

    static func text(
        phase: RecordingCuePhase,
        isOutputPreview: Bool,
        confirmsCancel: Bool,
        recordingFor elapsed: TimeInterval?
    ) -> String? {
        if phase == .processing, isOutputPreview { return outputPreview }
        guard case .recording(let caption) = phase else { return nil }
        if confirmsCancel { return cancelConfirmation }
        if let elapsed, elapsed >= doubleEscThreshold { return longRecordingEscHint }
        if let elapsed, elapsed > escHintDelay { return escHint }
        return caption
    }
}
