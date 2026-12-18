import Foundation

/// Count and optional age limits for stored history.
struct HistoryLimits: Equatable, Sendable {
    static let capacityChoices = [20, 50, 100, 200, 500, 1000]
    /// 0 means no age limit (bounded only by capacity).
    static let retentionDayChoices = [0, 1, 7, 30, 90, 365]
    static let defaultPersistedCapacity = 500

    var capacity: Int
    var retentionDays: Int

    static func normalizedCapacity(_ stored: Int) -> Int {
        capacityChoices.contains(stored) ? stored : defaultPersistedCapacity
    }

    static func normalizedRetentionDays(_ stored: Int) -> Int {
        retentionDayChoices.contains(stored) ? stored : 0
    }

    func isExpired(_ record: DictationRecord, now: Date) -> Bool {
        retentionDays > 0 && now.timeIntervalSince(record.finishedAt) >= Double(retentionDays) * 86_400
    }

    /// Removes expired records first, then keeps the newest `max(1, capacity)` records in insertion order.
    func kept(_ records: [DictationRecord], now: Date) -> [DictationRecord] {
        Array(records.filter { isExpired($0, now: now) == false }.prefix(max(1, capacity)))
    }
}
