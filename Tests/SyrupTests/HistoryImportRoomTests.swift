import Foundation
import Testing
@testable import Syrup

/// An import never removes results that are already in History unless the user agreed to that number.
@MainActor
struct HistoryImportRoomTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aFullHistoryKeepsItsResultsUntilTheUserAgreesToRemoveThem() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: testDomainName("SyrupImportRoom"))
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let own = results("own", count: 500, newest: 10_000)
        try JSONEncoder().encode(own).write(to: directory.appending(path: "history.json"))
        let store = HistoryStore(capacity: 500, persistenceEnabled: true, storageDirectory: directory, now: { now })
        #expect(store.records == own)
        var removed: [Set<UUID>] = []
        store.onRecordsRemoved = { removed.append($0) }
        let imported = results("imported", count: 450, newest: 0)

        #expect(store.previewImport(imported) == HistoryImportPreview(
            wouldDisplaceExisting: 450, wouldAdd: 450, wouldFitWithoutDisplacing: 0
        ))
        #expect(store.records == own)

        // Without the user's agreement nothing goes, and the result says that nothing fit.
        #expect(store.importRecords(imported) == HistoryImportResult(added: 0, trimmedByLimits: 450))
        #expect(store.records == own)
        #expect(removed.isEmpty)

        #expect(store.importRecords(imported, displacingAtMost: 450) == HistoryImportResult(
            added: 450, displacedExisting: 450
        ))
        #expect(store.records == imported + own.prefix(50))
        #expect(removed == [Set(own.dropFirst(50).map(\.id))])
        await store.flush()
        let reloaded = HistoryStore(capacity: 500, persistenceEnabled: true, storageDirectory: directory, now: { now })
        #expect(reloaded.records == store.records)
    }

    @Test func aPartlyFilledHistoryTakesTheNewestEntriesThatFit() {
        let store = HistoryStore(capacity: 500, now: { now })
        let own = results("own", count: 400, newest: 10_000)
        store.importRecords(own)
        let imported = results("imported", count: 450, newest: 0)

        #expect(store.previewImport(imported) == HistoryImportPreview(
            wouldDisplaceExisting: 350, wouldAdd: 450, wouldFitWithoutDisplacing: 100
        ))
        #expect(store.importRecords(imported) == HistoryImportResult(added: 100, trimmedByLimits: 350))
        #expect(store.records == imported.prefix(100) + own)
    }

    @Test func entriesOlderThanAFullHistoryDisplaceNothing() {
        let store = HistoryStore(capacity: 20, now: { now })
        let own = results("own", count: 20, newest: 0)
        store.importRecords(own)
        let older = results("older", count: 5, newest: 10_000)

        #expect(store.previewImport(older) == HistoryImportPreview())
        #expect(store.importRecords(older, displacingAtMost: .max) == HistoryImportResult(trimmedByLimits: 5))
        #expect(store.records == own)
    }

    @Test func aResultMadeWhileTheQuestionWasOpenDoesNotRaiseTheNumberRemoved() {
        let store = HistoryStore(capacity: 20, now: { now })
        let own = results("own", count: 19, newest: 10_000)
        store.importRecords(own)
        let imported = results("imported", count: 5, newest: 100)
        let agreed = store.previewImport(imported).wouldDisplaceExisting
        #expect(agreed == 4)

        let new = results("new", count: 1, newest: 0)
        store.append(new[0])
        #expect(store.previewImport(imported).wouldDisplaceExisting == 5)
        #expect(store.importRecords(imported, displacingAtMost: agreed) == HistoryImportResult(
            added: 4, trimmedByLimits: 1, displacedExisting: 4
        ))
        #expect(store.records == new + imported.prefix(4) + own.prefix(15))
    }

    @Test func resultsPastTheAgeLimitDoNotCountAsDisplaced() {
        var clock = now
        let store = HistoryStore(capacity: 20, retentionDays: 7, now: { clock })
        let own = results("own", count: 20, newest: 0)
        store.importRecords(own)
        clock = now.addingTimeInterval(7 * 86_400)
        let imported = [result("imported", at: clock.addingTimeInterval(-60))]
        let expired = [result("expired", at: clock.addingTimeInterval(-8 * 86_400))]

        #expect(store.previewImport(imported + expired) == HistoryImportPreview(wouldAdd: 1, wouldFitWithoutDisplacing: 1))
        #expect(store.importRecords(imported + expired) == HistoryImportResult(added: 1, trimmedByLimits: 1))
        #expect(store.records == imported)
    }

    @Test func duplicatesTakeNoRoom() {
        let store = HistoryStore(capacity: 20, now: { now })
        let own = results("own", count: 20, newest: 0)
        store.importRecords(own)
        // The same dictation under another ID, and one that is offered twice.
        let copy = result("own 3", at: own[3].finishedAt)
        let new = result("new", at: now)

        #expect(store.previewImport(own + [copy, new, new]) == HistoryImportPreview(
            wouldDisplaceExisting: 1, wouldAdd: 1, wouldFitWithoutDisplacing: 0
        ))
        #expect(store.importRecords(own + [copy, new, new], displacingAtMost: 1) == HistoryImportResult(
            added: 1, skippedDuplicates: 22, displacedExisting: 1
        ))
    }

    // MARK: - What the user reads

    @Test func theQuestionNamesTheExactNumber() {
        let many = CompetitorMigrationCopy.displacementAlert(
            for: .wisprFlow,
            preview: HistoryImportPreview(wouldDisplaceExisting: 350, wouldAdd: 450, wouldFitWithoutDisplacing: 100)
        )
        #expect(many.title == "Remove 350 results from History?")
        #expect(many.message == "Importing 450 dictations from Wispr Flow removes the 350 oldest results already in History to stay within your limit. This can't be undone.")

        let one = CompetitorMigrationCopy.displacementAlert(
            for: .wisprFlow, preview: HistoryImportPreview(wouldDisplaceExisting: 1, wouldAdd: 1)
        )
        #expect(one.title == "Remove 1 result from History?")
        #expect(one.message == "Importing 1 dictation from Wispr Flow removes the oldest result already in History to stay within your limit. This can't be undone.")
    }

    @Test func theResultCountsEverythingThatHappened() {
        let everything = CompetitorMigrationCopy.historyAlert(
            for: .superwhisper,
            result: HistoryImportResult(added: 450, skippedDuplicates: 3, trimmedByLimits: 1, displacedExisting: 350),
            persistsHistory: true,
            skippedEntries: 2,
            unreadableFiles: 1
        )
        #expect(everything.title == "Imported from Superwhisper")
        #expect(everything.message == "Imported 450 dictations from Superwhisper (text only; audio is never copied). "
            + "Removed 350 older results from History to make room. Skipped 3 duplicates. "
            + "Left out 1 entry that did not fit your history limits. "
            + "Skipped 2 entries without text or a readable date. "
            + "1 file could not be read, so some dictations may be missing.")
    }

    @Test(arguments: [
        (HistoryImportResult(), "No history imported", "History was being changed"),
        (HistoryImportResult(trimmedByLimits: 450), "No history imported", "capacity or retention window"),
        // Some were already there, but the rest were not, so this is not "up to date".
        (HistoryImportResult(skippedDuplicates: 2, trimmedByLimits: 5), "No history imported", "capacity or retention window"),
        (HistoryImportResult(skippedDuplicates: 7), "Already up to date", "already in Syrup History"),
    ])
    func anImportThatAddsNothingSaysWhy(result: HistoryImportResult, title: String, reason: String) {
        let alert = CompetitorMigrationCopy.historyAlert(for: .typeless, result: result, persistsHistory: false)
        #expect(alert.title == title)
        #expect(alert.message.contains(reason))
        #expect(alert.message.contains("stay in memory") == false)
    }

    private func results(_ name: String, count: Int, newest secondsAgo: Int) -> [DictationRecord] {
        (0..<count).map { result("\(name) \($0)", at: now.addingTimeInterval(-Double(secondsAgo + $0))) }
    }

    private func result(_ transcript: String, at date: Date) -> DictationRecord {
        DictationRecord(
            id: UUID(), finishedAt: date, transcript: transcript, output: nil,
            transformation: .custom(workflowName: "Tidy", instruction: "Tidy up"), outcome: .success
        )
    }
}
