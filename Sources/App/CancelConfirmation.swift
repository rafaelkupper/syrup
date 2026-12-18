import Foundation

/// Pure decision for the double-Esc guard on long active recordings.
enum CancelConfirmation {
    static let threshold: Duration = .seconds(30)
    static let window: Duration = .seconds(4)

    enum Decision: Equatable {
        case cancelNow
        case arm(deadline: ContinuousClock.Instant)
    }

    /// Evaluates an Esc press during active capture.
    /// Synchronous deadline check ensures an expired window never cancels even before its sleep task yields.
    static func decision(
        startedAt: ContinuousClock.Instant,
        now: ContinuousClock.Instant,
        currentDeadline: ContinuousClock.Instant?
    ) -> Decision {
        guard startedAt.duration(to: now) >= threshold else {
            return .cancelNow
        }
        if let currentDeadline, now < currentDeadline {
            return .cancelNow
        }
        return .arm(deadline: now + window)
    }
}
