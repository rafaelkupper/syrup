import Foundation

/// Pure caption selection for the floating recording cue.
enum RecordingCueCaption {
    static let cancelConfirmation = "Press Esc again to cancel"
    static let longRecordingEscHint = "Esc twice to cancel"
    static let escHint = "esc to cancel"
    static let outputPreview = "Writing result"
    static let escHintDelay: TimeInterval = 5
    static let doubleEscThreshold: TimeInterval = 30

    static func normalizedCancelShortcut(_ shortcut: String?) -> String? {
        guard let trimmed = shortcut?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.isEmpty == false,
              trimmed != "Esc",
              trimmed != "⎋"
        else {
            return nil
        }
        return trimmed
    }

    static func cancelConfirmationText(for cancelShortcut: String? = nil) -> String {
        guard let custom = normalizedCancelShortcut(cancelShortcut) else {
            return cancelConfirmation
        }
        return "Press \(custom) again to cancel"
    }

    static func longRecordingHintText(for cancelShortcut: String? = nil) -> String {
        guard let custom = normalizedCancelShortcut(cancelShortcut) else {
            return longRecordingEscHint
        }
        return "\(custom) twice to cancel"
    }

    static func cancelHintText(for cancelShortcut: String? = nil) -> String {
        guard let custom = normalizedCancelShortcut(cancelShortcut) else {
            return escHint
        }
        return "\(custom) to cancel"
    }

    static func text(
        phase: RecordingCuePhase,
        isOutputPreview: Bool,
        confirmsCancel: Bool,
        recordingFor elapsed: TimeInterval?,
        cancelShortcut: String? = nil,
        processingLabel: String? = nil
    ) -> String? {
        if phase == .processing {
            if isOutputPreview { return outputPreview }
            return processingLabel
        }
        guard case .recording(let caption) = phase else { return nil }
        if confirmsCancel { return cancelConfirmationText(for: cancelShortcut) }
        if let elapsed, elapsed >= doubleEscThreshold { return longRecordingHintText(for: cancelShortcut) }
        if let elapsed, elapsed > escHintDelay { return cancelHintText(for: cancelShortcut) }
        return caption
    }
}
