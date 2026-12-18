import Foundation

enum SpeechModelIdleTimeout: Int, CaseIterable, Identifiable, Sendable {
    case never = 0
    case fiveMinutes = 5
    case fifteenMinutes = 15
    case thirtyMinutes = 30
    case oneHour = 60

    var id: Int { rawValue }
    var interval: Duration? { self == .never ? nil : .seconds(rawValue * 60) }
    var displayName: String {
        switch self {
        case .never: "Never"
        case .fiveMinutes: "After 5 minutes"
        case .fifteenMinutes: "After 15 minutes"
        case .thirtyMinutes: "After 30 minutes"
        case .oneHour: "After 1 hour"
        }
    }
}
