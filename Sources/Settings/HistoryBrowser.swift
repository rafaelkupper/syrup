import Foundation

struct HistoryDay: Identifiable, Equatable {
    let day: Date
    let records: [DictationRecord]

    var id: Date { day }
}

/// Text prepared once for searches that ignore case, accents, and character width. `contains` answers
/// what `original.range(of:options:)` would, without folding the text again for every search.
struct SearchText {
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    let original: String
    /// The text with those differences removed, as UTF-8.
    let folded: [UInt8]
    /// No scalar joins its neighbors into one character, so what `folded` contains, the original does.
    private let isPlain: Bool
    /// Folding made a character longer, such as "ß" into "ss". A match may then cover half of it, so
    /// only the original can confirm one.
    private let hasExpansion: Bool

    init(_ text: String) {
        original = text
        var bytes = Array(text.utf8)
        if bytes.allSatisfy({ $0 < 0x80 }) {
            for index in bytes.indices where (0x41...0x5A).contains(bytes[index]) {
                bytes[index] |= 0x20
            }
            folded = bytes
            isPlain = true
            hasExpansion = false
            return
        }
        let foldedText = text.folding(options: Self.options, locale: nil)
        let scalars = text.unicodeScalars
        folded = Array(foldedText.utf8)
        isPlain = scalars.count == text.count && scalars.allSatisfy(Self.standsAlone)
        hasExpansion = foldedText.unicodeScalars.count != scalars.count
    }

    func contains(_ term: SearchText) -> Bool {
        if isPlain, term.isPlain, term.hasExpansion == false {
            let isFound = folded.withUnsafeBytes { text in
                term.folded.withUnsafeBytes { word in
                    memmem(text.baseAddress, text.count, word.baseAddress, word.count) != nil
                }
            }
            if isFound == false || hasExpansion == false { return isFound }
        }
        return original.range(of: term.original, options: Self.options) != nil
    }

    private static func standsAlone(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII { return true }
        // Halfwidth voicing marks and skin tones join the character before them without being marks.
        if scalar.properties.isGraphemeExtend || scalar.properties.isEmojiModifier { return false }
        return switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .format, .control, .surrogate, .privateUse, .unassigned:
            false
        default:
            true
        }
    }
}

/// The search text of every result, kept in memory between searches so that typing folds each result
/// once. Never logged or saved.
final class HistorySearchIndex {
    private(set) var entries: [UUID: [SearchText]] = [:]

    /// The searchable text of a record, folded again only when it changed.
    func fields(of record: DictationRecord) -> [SearchText] {
        let texts = HistoryBrowser.searchableTexts(of: record)
        if let known = entries[record.id], known.map(\.original) == texts { return known }
        let fields = texts.map(SearchText.init)
        entries[record.id] = fields
        return fields
    }

    /// Forgets results that are no longer in History.
    func keepOnly(_ records: [DictationRecord]) {
        guard entries.isEmpty == false else { return }
        let ids = Set(records.map(\.id))
        entries = entries.filter { ids.contains($0.key) }
    }

    func removeAll() {
        entries = [:]
    }
}

/// Pure search, day grouping, and presentation helpers for History.
enum HistoryBrowser {
    static let homeRecentLimit = 5

    /// The records that contain every word of the query. A view that searches again on each keystroke
    /// passes the index it keeps.
    static func filter(
        _ records: [DictationRecord],
        query: String,
        index: HistorySearchIndex = HistorySearchIndex()
    ) -> [DictationRecord] {
        index.keepOnly(records)
        let terms = query.split(whereSeparator: \.isWhitespace).map { SearchText(String($0)) }
        guard terms.isEmpty == false else { return records }

        return records.filter { record in
            let fields = index.fields(of: record)
            return terms.allSatisfy { term in fields.contains { $0.contains(term) } }
        }
    }

    fileprivate static func searchableTexts(of record: DictationRecord) -> [String] {
        [searchableOutput(for: record), record.transcript, record.transformation.displayName]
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
