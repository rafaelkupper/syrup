import Foundation
import Testing
@testable import Syrup

@MainActor
struct HistoryBrowserTests {
    @Test
    func filterSupportsMultiTokenDiacriticWidthAndExcludesFailedRevisionBase() {
        let translated = makeRecord(
            transcript: "café da manhã em São Paulo",
            output: "Morning coffee in Sao Paulo",
            transformation: .translation(targetLanguage: "English", toneInstruction: "")
        )
        let polished = makeRecord(
            transcript: "ａｂｃ draft",
            output: "ABC draft.",
            transformation: .polish(workflowName: "Clean Email", intensity: .standard, toneInstruction: "")
        )
        let failedRevision = makeRecord(
            transcript: "make it shorter",
            output: "SecretUnrevisedBaseText",
            transformation: .revision(adjustment: "make it shorter", instruction: "Revise"),
            outcome: .failed(message: "Timeout")
        )
        let succeededRevision = makeRecord(
            transcript: "more formal",
            output: "DeliveredRevisedText",
            transformation: .revision(adjustment: "more formal", instruction: "Revise"),
            outcome: .success
        )
        let failedNoOutput = makeRecord(
            transcript: "raw failed words",
            output: nil,
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .failed(message: "Offline")
        )
        let records = [translated, polished, failedRevision, succeededRevision, failedNoOutput]

        #expect(HistoryBrowser.filter(records, query: "   \n\t ").map(\.id) == records.map(\.id))
        // Diacritic and case insensitive across transcript & output.
        #expect(HistoryBrowser.filter(records, query: "cafe sao").map(\.id) == [translated.id])
        // Width insensitive and multi-token AND across displayName + transcript.
        #expect(HistoryBrowser.filter(records, query: "clean abc").map(\.id) == [polished.id])
        // Multi-token requires ALL tokens to match.
        #expect(HistoryBrowser.filter(records, query: "clean missing").isEmpty)
        // Failed revision excludes preserved base output from search, but still matches adjustment & displayName.
        #expect(HistoryBrowser.filter(records, query: "SecretUnrevisedBaseText").isEmpty)
        #expect(HistoryBrowser.filter(records, query: "revise shorter").map(\.id) == [failedRevision.id])
        // Succeeded revision searches delivered output.
        #expect(HistoryBrowser.filter(records, query: "DeliveredRevisedText").map(\.id) == [succeededRevision.id])
        // Failed translation with nil output still searches transcript & displayName.
        #expect(HistoryBrowser.filter(records, query: "translate failed").map(\.id) == [failedNoOutput.id])
    }

    @Test
    func daysGroupsPreservingOrderWithoutDuplicatesOnNonMonotonicTimestamps() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        let todayMorning = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 9)))
        let todayNoon = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12)))
        let yesterdayAfternoon = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 14, hour: 15)))
        let earlierDay = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 18)))

        let r1 = makeRecord(transcript: "noon", finishedAt: todayNoon)
        let r2 = makeRecord(transcript: "yesterday", finishedAt: yesterdayAfternoon)
        let r3 = makeRecord(transcript: "morning", finishedAt: todayMorning)
        let r4 = makeRecord(transcript: "earlier", finishedAt: earlierDay)

        let grouped = HistoryBrowser.days([r1, r2, r3, r4], calendar: calendar)
        #expect(grouped.count == 3)
        #expect(grouped.map(\.id) == grouped.map(\.day))
        #expect(grouped[0].records.map(\.transcript) == ["noon", "morning"])
        #expect(grouped[1].records.map(\.transcript) == ["yesterday"])
        #expect(grouped[2].records.map(\.transcript) == ["earlier"])

        let locale = Locale(identifier: "en_US_POSIX")
        #expect(HistoryBrowser.title(for: grouped[0].day, now: todayNoon, calendar: calendar, locale: locale) == "Today")
        #expect(HistoryBrowser.title(for: grouped[1].day, now: todayNoon, calendar: calendar, locale: locale) == "Yesterday")
        let expectedEarlier = grouped[2].day.formatted(Date.FormatStyle(
            date: .complete, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone
        ))
        #expect(HistoryBrowser.title(for: grouped[2].day, now: todayNoon, calendar: calendar, locale: locale) == expectedEarlier)
    }

    @Test
    func compactRecentLimitRetentionTitlesChoicesPrunedCountAndNavigationTab() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let records = (0..<8).map { index in
            makeRecord(transcript: "r\(index)", finishedAt: now.addingTimeInterval(Double(-index * 86_400)))
        }
        #expect(HistoryBrowser.compactRecent(records).map(\.transcript) == ["r0", "r1", "r2", "r3", "r4"])

        #expect(HistoryBrowser.retentionTitle(for: 0) == "Forever")
        #expect(HistoryBrowser.retentionTitle(for: 1) == "1 day")
        #expect(HistoryBrowser.retentionTitle(for: 7) == "7 days")
        #expect(HistoryBrowser.retentionTitle(for: 30) == "30 days")
        #expect(HistoryBrowser.retentionTitle(for: 90) == "90 days")
        #expect(HistoryBrowser.retentionTitle(for: 365) == "1 year")

        #expect(HistoryBrowser.capacityChoices(including: 500) == HistoryLimits.capacityChoices)
        #expect(HistoryBrowser.capacityChoices(including: 75) == [20, 50, 75, 100, 200, 500, 1000])
        #expect(HistoryBrowser.retentionDayChoices(including: 30) == HistoryLimits.retentionDayChoices)
        #expect(HistoryBrowser.retentionDayChoices(including: 14) == [0, 1, 7, 14, 30, 90, 365])

        #expect(HistoryBrowser.prunedCount(for: records, limits: HistoryLimits(capacity: 20, retentionDays: 0), now: now) == 0)
        #expect(HistoryBrowser.prunedCount(for: records, limits: HistoryLimits(capacity: 5, retentionDays: 0), now: now) == 3)
        #expect(HistoryBrowser.prunedCount(for: records, limits: HistoryLimits(capacity: 20, retentionDays: 3), now: now) == 5)

        let tabs = SettingsNavigation.Tab.allCases
        #expect(tabs.firstIndex(of: .history) == 1)
        #expect(SettingsNavigation.Tab.history.title == "History")
        #expect(SettingsNavigation.Tab.history.systemImage == "clock")
    }

    private func makeRecord(
        transcript: String,
        output: String? = "output",
        transformation: DictationRecord.TransformationSnapshot = .translation(targetLanguage: "English", toneInstruction: ""),
        outcome: DictationRecord.Outcome = .success,
        finishedAt: Date = Date(timeIntervalSince1970: 1_800_000_000)
    ) -> DictationRecord {
        DictationRecord(
            id: UUID(),
            finishedAt: finishedAt,
            transcript: transcript,
            output: output,
            transformation: transformation,
            outcome: outcome,
            provider: .openAICompatible
        )
    }
}
