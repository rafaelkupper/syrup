import Foundation

struct HistoryDay: Identifiable, Equatable {
    let day: Date
    let records: [DictationRecord]

    var id: Date { day }
}

/// Pure search, day grouping, and presentation helpers for History.
enum HistoryBrowser {
    static let homeRecentLimit = 5

    static func filter(_ records: [DictationRecord], query: String) -> [DictationRecord] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard terms.isEmpty == false else { return records }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return records.filter { record in
            let fields = [
                searchableOutput(for: record),
                record.transcript,
                record.transformation.displayName,
            ]
            return terms.allSatisfy { term in
                fields.contains { field in
                    field.range(of: term, options: options) != nil
                }
            }
        }
    }

    static func days(_ records: [DictationRecord], calendar: Calendar) -> [HistoryDay] {
        var order: [Date] = []
        var grouped: [Date: [DictationRecord]] = [:]
        for record in records {
            let day = calendar.startOfDay(for: record.finishedAt)
            if grouped[day] == nil {
                order.append(day)
            }
            grouped[day, default: []].append(record)
        }
        return order.map { HistoryDay(day: $0, records: grouped[$0] ?? []) }
    }

    static func title(for day: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if calendar.isDate(day, inSameDayAs: now) {
            return "Today"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return day.formatted(Date.FormatStyle(
            date: .complete,
            time: .omitted,
            locale: locale,
            calendar: calendar,
            timeZone: calendar.timeZone
        ))
    }

    static func compactRecent(_ records: [DictationRecord]) -> [DictationRecord] {
        Array(records.prefix(homeRecentLimit))
    }

    static func retentionTitle(for days: Int) -> String {
        switch days {
        case 0:
            "Forever"
        case 1:
            "1 day"
        case 365:
            "1 year"
        default:
            "\(days) days"
        }
    }

    static func capacityChoices(including current: Int) -> [Int] {
        if HistoryLimits.capacityChoices.contains(current) {
            return HistoryLimits.capacityChoices
        }
        return (HistoryLimits.capacityChoices + [current]).sorted()
    }

    static func retentionDayChoices(including current: Int) -> [Int] {
        if HistoryLimits.retentionDayChoices.contains(current) {
            return HistoryLimits.retentionDayChoices
        }
        return (HistoryLimits.retentionDayChoices + [current]).sorted()
    }

    static func prunedCount(for records: [DictationRecord], limits: HistoryLimits, now: Date) -> Int {
        records.count - limits.kept(records, now: now).count
    }

    private static func searchableOutput(for record: DictationRecord) -> String {
        if case .failed = record.outcome, case .revision = record.transformation {
            return ""
        }
        return record.output ?? ""
    }
}
