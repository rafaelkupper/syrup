import CryptoKit
import Foundation
import Testing
@testable import Syrup

/// Saved history that this build cannot read is kept until the user clears it, turns Keep history off,
/// or it passes the age limit. The next dictation never replaces it.
@MainActor
struct UnreadableHistoryTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aFileThatCannotBeReadIsSetAsideAndNeverReplaced() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let truncated = Data(#"[{"id":"4F1C","transcript":"cut o"#.utf8)
        try folder.write(truncated)

        let store = folder.store()
        #expect(store.records.isEmpty)
        #expect(store.persistenceError?.contains("Clear History deletes it") == true)
        #expect(store.holdsUnreadableHistory)
        let digest = SHA256.hash(data: truncated).prefix(8).map { String(format: "%02x", $0) }.joined()
        let backup = folder.url.appending(path: "history.unreadable.\(digest).json")
        #expect(try folder.contents() == [backup.lastPathComponent])
        #expect(try Data(contentsOf: backup) == truncated)
        #expect(try folder.permissions(of: backup) == 0o600)

        store.append(result("next", at: now))
        await store.flush()
        #expect(try Data(contentsOf: backup) == truncated)

        // The next launch reads the new file without repeating the message, and still offers to clear.
        let relaunched = folder.store()
        #expect(relaunched.records.map(\.transcript) == ["next"])
        #expect(relaunched.persistenceError == nil)
        #expect(relaunched.holdsUnreadableHistory)
    }

    @Test func onlyTheNewestUnreadableFileIsKept() throws {
        let folder = try Folder()
        defer { folder.remove() }
        for content in ["first", "second", "second"] {
            try folder.write(Data(content.utf8))
            _ = folder.store()
        }
        let backups = try folder.contents()
        #expect(backups.count == 1)
        #expect(try Data(contentsOf: folder.url.appending(path: backups[0])) == Data("second".utf8))
    }

    @Test(arguments: ["clear", "turn Keep history off", "launch with Keep history off"])
    func theUnreadableFileGoesWithTheHistory(action: String) async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.write(Data("not json".utf8))
        let store = folder.store()
        store.append(result("next", at: now))
        await store.flush()
        #expect(try folder.contents().count == 2)

        switch action {
        case "clear":
            #expect(await store.clear())
        case "turn Keep history off":
            #expect(await store.setPersistenceEnabled(false))
        default:
            let relaunched = folder.store(persistenceEnabled: false)
            await relaunched.deleteLeftoverFileIfPersistenceIsOff()
            #expect(relaunched.persistenceError == nil)
        }

        #expect(try folder.contents().isEmpty)
        if action != "launch with Keep history off" {
            #expect(store.persistenceError == nil)
            #expect(store.holdsUnreadableHistory == false)
        }
    }

    @Test func aFileThatCannotBeMovedBlocksSavingUntilHistoryIsCleared() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let unreadable = Data("not json".utf8)
        try folder.write(unreadable)
        try folder.setPermissions(0o500)
        let store = folder.store()
        #expect(store.persistenceError?.contains("new results are not saved") == true)
        #expect(await store.clear() == false)

        try folder.setPermissions(0o700)
        store.append(result("not saved", at: now))
        await store.flush()
        #expect(try Data(contentsOf: folder.file) == unreadable)
        #expect(store.holdsUnreadableHistory)

        #expect(await store.clear())
        #expect(store.holdsUnreadableHistory == false)
        store.append(result("saved", at: now))
        await store.flush()
        #expect(folder.store().records.map(\.transcript) == ["saved"])
        #expect(try folder.contents() == ["history.json"])
    }

    @Test func clearingWorksWhenNothingWasEverSaved() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: testDomainName("SyrupNoHistoryFolder"))
        let store = HistoryStore(persistenceEnabled: true, storageDirectory: folder)
        #expect(await store.clear())
        #expect(store.persistenceError == nil)
    }

    @Test func anUnreadableFilePastTheAgeLimitIsDeleted() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.write(Data("not json".utf8))
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: folder.file.path)
        var clock = now.addingTimeInterval(7 * 86_400 - 1)
        let store = HistoryStore(retentionDays: 7, persistenceEnabled: true, storageDirectory: folder.url, now: { clock })
        store.prune()
        await store.flush()
        #expect(try folder.contents().count == 1)
        #expect(store.holdsUnreadableHistory)

        clock = now.addingTimeInterval(7 * 86_400)
        store.prune()
        await store.flush()
        #expect(try folder.contents().isEmpty)
        #expect(store.holdsUnreadableHistory == false)
    }

    // MARK: - Single results

    @Test func aResultThisBuildCannotReadIsWrittenBackInItsPlace() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let unknown = try unknownResult("from a newer Syrup", at: now.addingTimeInterval(-20))
        try folder.write(rows: [
            row(result("newer", at: now.addingTimeInterval(-10))), unknown, row(result("older", at: now.addingTimeInterval(-30))),
        ])
        let store = folder.store()
        #expect(store.records.map(\.transcript) == ["newer", "older"])
        #expect(store.persistenceError == nil)
        #expect(store.holdsUnreadableHistory)

        store.append(result("newest", at: now))
        await store.flush()
        #expect(try folder.transcripts() == ["newest", "newer", "from a newer Syrup", "older"])
        #expect(try folder.rows()[2] as NSDictionary == unknown as NSDictionary)

        // A second launch keeps it as well, and clearing History deletes it.
        let relaunched = folder.store()
        relaunched.remove(id: try #require(relaunched.records.first).id)
        await relaunched.flush()
        #expect(try folder.transcripts() == ["newer", "from a newer Syrup", "older"])
        #expect(await relaunched.clear())
        relaunched.append(result("after clearing", at: now))
        await relaunched.flush()
        #expect(try folder.transcripts() == ["after clearing"])
        #expect(relaunched.holdsUnreadableHistory == false)
    }

    @Test func resultsThisBuildCannotReadFollowTheCountLimit() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let readable = (0..<20).map { result("readable \($0)", at: now.addingTimeInterval(-Double($0 * 60))) }
        try folder.write(rows: try readable.map(row) + [
            unknownResult("newer than the oldest", at: now.addingTimeInterval(-90)),
            unknownResult("older than a full history", at: now.addingTimeInterval(-5_000)),
        ])
        let store = HistoryStore(capacity: 20, persistenceEnabled: true, storageDirectory: folder.url, now: { now })
        store.prune()
        await store.flush()
        #expect(try folder.transcripts().filter { $0.contains("than") } == ["newer than the oldest"])
        #expect(store.records == readable)
    }

    @Test func resultsThisBuildCannotReadFollowTheAgeLimit() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let readable = result("readable", at: now)
        try folder.write(rows: [row(readable), unknownResult("an hour older", at: now.addingTimeInterval(-3_600))])
        var clock = now
        let store = HistoryStore(retentionDays: 1, persistenceEnabled: true, storageDirectory: folder.url, now: { clock })
        store.prune()
        await store.flush()
        #expect(try folder.transcripts() == ["readable", "an hour older"])

        // It goes by itself, not only when a result this build can read goes as well.
        clock = now.addingTimeInterval(86_400 - 3_600)
        store.prune()
        await store.flush()
        #expect(try folder.transcripts() == ["readable"])
        #expect(store.records == [readable])
        #expect(store.holdsUnreadableHistory == false)
    }

    // MARK: - Helpers

    private struct Folder {
        let url = FileManager.default.temporaryDirectory.appending(
            path: testDomainName("SyrupUnreadableHistory"), directoryHint: .isDirectory
        )
        var file: URL { url.appending(path: "history.json") }

        init() throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        func remove() {
            try? setPermissions(0o700)
            try? FileManager.default.removeItem(at: url)
        }

        @MainActor func store(persistenceEnabled: Bool = true) -> HistoryStore {
            HistoryStore(persistenceEnabled: persistenceEnabled, storageDirectory: url)
        }

        func write(_ data: Data) throws { try data.write(to: file) }
        func write(rows: [[String: Any]]) throws { try write(JSONSerialization.data(withJSONObject: rows)) }

        func rows() throws -> [[String: Any]] {
            try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        }

        func transcripts() throws -> [String] { try rows().compactMap { $0["transcript"] as? String } }
        func contents() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }

        func permissions(of file: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        }

        func setPermissions(_ permissions: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
    }

    private func result(_ transcript: String, at date: Date) -> DictationRecord {
        DictationRecord(
            id: UUID(), finishedAt: date, transcript: transcript, output: nil,
            transformation: .custom(workflowName: "Tidy", instruction: "Tidy up"), outcome: .success
        )
    }

    private func row(_ record: DictationRecord) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
    }

    /// A result as a newer build might write it, of a kind this build does not know.
    private func unknownResult(_ transcript: String, at date: Date) throws -> [String: Any] {
        var row = try row(result(transcript, at: date))
        row["transformation"] = ["kind": "hologram", "depth": 0.1]
        row["addedLater"] = ["nested": [1, 2, 3]]
        return row
    }
}
