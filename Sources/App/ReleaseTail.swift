import Foundation

enum ReleaseTail {
    private static let nearSilence = -50.0
    private static let roomNoiseHeadroom = 5.0
    static let quietLevel = nearSilence + roomNoiseHeadroom
    /// Continuous quiet audio required before stopping without waiting for the deadline,
    /// so brief consonant closures in 20 ms buffers do not clip the trailing word.
    static let quietDuration: Duration = .milliseconds(80)
    static let deadline: Duration = .milliseconds(200)

    enum Event: Sendable {
        case bufferLevel(dBFS: Double, quietDuration: Duration = quietDuration)
        case deadlineReached
    }

    enum Decision: Equatable, Sendable {
        case `continue`
        case finish
    }

    static func isQuiet(dBFS: Double) -> Bool {
        dBFS < quietLevel
    }

    static func nextQuietDuration(
        after dBFS: Double,
        bufferDuration: Duration,
        accumulated: Duration
    ) -> Duration {
        guard isQuiet(dBFS: dBFS) else { return .zero }
        let updated = accumulated + max(bufferDuration, .zero)
        return min(updated, quietDuration)
    }

    static func decision(after event: Event) -> Decision {
        switch event {
        case .bufferLevel(let dBFS, let quietDuration):
            isQuiet(dBFS: dBFS) && quietDuration >= Self.quietDuration ? .finish : .continue
        case .deadlineReached:
            .finish
        }
    }
}
