import Foundation
import SQLite3
import Testing
@testable import Syrup

/// Which entries an import finds in another app's files, and what it says when it cannot read them.
struct CompetitorHistorySourceTests {
    // MARK: - Newest entries first

    @Test(arguments: [
        // Written in order, written newest first, and without row IDs.
        ("n", ""), ("8001 - n", ""), ("n * 7919 % 8009", "WITHOUT ROWID"),
    ])
    func aLargeDatabaseGivesItsNewestEntries(order: String, options: String) throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.database("flow.sqlite", """
            CREATE TABLE History (transcriptEntityId TEXT PRIMARY KEY, asrText TEXT, timestamp INTEGER) \(options);
            INSERT INTO History SELECT 'id ' || age, 'entry ' || age, (1764600000 - age) * 1000 FROM (
                WITH RECURSIVE rows(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM rows WHERE n < 8000)
                SELECT \(order) AS age FROM rows
            );
            """)

        let payload = try CompetitorMigrationImporter.importHistory(from: .wisprFlow, at: folder.url)
        #expect(payload.records.count == 5_000)
        let dates = payload.records.map(\.finishedAt)
        #expect(dates == dates.sorted(by: >))
        #expect(dates.first == Date(timeIntervalSince1970: 1_764_599_999))
        #expect(payload.skippedEntries == 0)
        if options.isEmpty {
            #expect(payload.records.last?.transcript == "entry 5000")
        }
    }

    @Test func withoutATimeColumnTheLastRowsWrittenComeFirst() throws {
        let folder = try Folder()
        defer { folder.remove() }
        let database = try folder.database("flow.sqlite", """
            CREATE TABLE History (asrText TEXT);
            INSERT INTO History VALUES ('first'), ('second'), ('third');
            CREATE TABLE Bare (name TEXT PRIMARY KEY) WITHOUT ROWID;
            INSERT INTO Bare VALUES ('only');
            """)
        let reader = try ReadOnlySQLiteReader(url: database)
        func texts(_ table: String, _ column: String, _ order: ReadOnlySQLiteReader.RowOrder) throws -> [String?] {
            try reader.readRows(from: table, columns: [column], order: order, limit: 2).map { $0[column] }
        }
        #expect(try texts("History", "asrText", .newestFirst(by: nil)) == ["third", "second"])
        // A column the table does not have is never put into the query.
        #expect(try texts("History", "asrText", .newestFirst(by: "timestamp; --")) == ["third", "second"])
        #expect(try texts("History", "asrText", .stored) == ["first", "second"])
        #expect(try texts("Bare", "name", .newestFirst(by: nil)) == ["only"])
    }

    @Test func theEntryLimitAppliesAfterSortingEverySource() throws {
        let folder = try Folder()
        defer { folder.remove() }
        func entries(_ seconds: [Int]) -> String {
            seconds.map { #"{"transcript":"\#($0)","timestamp":\#(1_764_600_000 + $0)}"# }.joined(separator: ",")
        }
        try folder.write("a-history.json", "[\(entries([1, 2, 3, 8]))]")
        try folder.write("b-history.json", #"{"history":[\#(entries([4, 5, 9]))]}"#)
        try folder.database("flow.sqlite", """
            CREATE TABLE History (asrText TEXT, timestamp INTEGER);
            INSERT INTO History VALUES ('6', 1764600006), ('7', 1764600007), ('0', 1764600000);
            """)

        let payload = try CompetitorMigrationImporter.importHistory(from: .aquaVoice, at: folder.url, limit: 5)
        #expect(payload.records.map(\.transcript) == ["9", "8", "7", "6", "5"])
    }

    @Test func theFileLimitDropsTheFilesChangedLongestAgo() throws {
        let folder = try Folder()
        defer { folder.remove() }
        let files = CompetitorMigrationImporter.maximumJSONFiles + 3
        for day in 0..<files {
            // Named so that the newest file sorts last.
            let name = String(format: "history-%03d.json", day)
            try folder.write(name, #"[{"transcript":"day \#(day)","timestamp":\#(1_764_600_000 + day * 86_400)}]"#)
            try folder.setChanged(name, Date(timeIntervalSince1970: Double(1_764_600_000 + day * 86_400)))
            // Files that hold no history do not use up the limit.
            try folder.write("aaa-\(day).json", "{}")
        }

        let payload = try CompetitorMigrationImporter.importHistory(from: .typeless, at: folder.url)
        #expect(payload.records.map(\.transcript) == (3..<files).reversed().map { "day \($0)" })
    }

    @Test func aSearchTableDoesNotRepeatTheHistory() throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.database("flow.sqlite", """
            CREATE TABLE History (id TEXT, asrText TEXT, timestamp INTEGER);
            INSERT INTO History VALUES ('1', 'one', 1764600001), ('2', 'two', 1764600002);
            CREATE VIRTUAL TABLE History_fts USING fts5(asrText, timestamp);
            INSERT INTO History_fts SELECT asrText, timestamp FROM History;
            """)
        let payload = try CompetitorMigrationImporter.importHistory(from: .wisprFlow, at: folder.url)
        #expect(payload.records.map(\.transcript) == ["two", "one"])
    }

    // MARK: - Databases that are hard to read

    /// An app that quits cleanly leaves its write-ahead database without the files beside it.
    @Test(arguments: ["plain", "with space", "odd?name#50%25é"])
    func aCleanlyClosedDatabaseIsReadWithoutTouchingItsFolder(name: String) throws {
        let folder = try Folder(name)
        defer { folder.remove() }
        try folder.database("flow.sqlite", """
            PRAGMA journal_mode = WAL;
            CREATE TABLE History (id TEXT, asrText TEXT, timestamp INTEGER);
            INSERT INTO History VALUES ('1', 'hello', 1764600000);
            CREATE TABLE Dictionary (word TEXT);
            INSERT INTO Dictionary VALUES ('Kubernetes');
            """)
        #expect(try folder.contents() == ["flow.sqlite"])

        let history = try CompetitorMigrationImporter.importHistory(from: .wisprFlow, at: folder.url)
        #expect(history.records.map(\.transcript) == ["hello"])
        #expect(history.unreadableFiles == 0)
        let vocabulary = try CompetitorMigrationImporter.importVocabulary(from: .wisprFlow, at: folder.url)
        #expect(vocabulary.terms.map(\.term) == ["Kubernetes"])
        #expect(try folder.contents() == ["flow.sqlite"])
    }

    @Test func entriesStillInTheWriteAheadFileAreRead() throws {
        let folder = try Folder()
        defer { folder.remove() }
        var writer: OpaquePointer?
        defer { sqlite3_close(writer) }
        try folder.database("flow.sqlite", """
            PRAGMA journal_mode = WAL;
            CREATE TABLE History (asrText TEXT, timestamp INTEGER);
            INSERT INTO History VALUES ('saved', 1764600000);
            PRAGMA wal_checkpoint(TRUNCATE);
            INSERT INTO History VALUES ('only in the write-ahead file', 1764600001);
            """, keepingOpen: &writer)
        let payload = try CompetitorMigrationImporter.importHistory(from: .wisprFlow, at: folder.url)
        #expect(payload.records.map(\.transcript) == ["only in the write-ahead file", "saved"])

        // Copied without the index file into a folder where SQLite cannot make one: an older version of
        // the history must not pass for the whole.
        let copy = try Folder()
        defer { copy.remove() }
        for suffix in ["", "-wal"] {
            try FileManager.default.copyItem(
                at: folder.url.appending(path: "flow.sqlite" + suffix), to: copy.url.appending(path: "flow.sqlite" + suffix)
            )
        }
        try copy.setPermissions(0o500)
        #expect(throws: CompetitorMigrationError.unreadableSource) {
            try CompetitorMigrationImporter.importHistory(from: .wisprFlow, at: copy.url)
        }
    }

    /// Reading past another app's lock could mix old and new pages.
    @Test func aLockedDatabaseIsNotReadAnotherWay() throws {
        let folder = try Folder()
        defer { folder.remove() }
        var writer: OpaquePointer?
        defer { sqlite3_close(writer) }
        let database = try folder.database("flow.sqlite", """
            CREATE TABLE History (asrText TEXT, timestamp INTEGER);
            BEGIN EXCLUSIVE;
            """, keepingOpen: &writer)
        #expect(throws: ReadOnlySQLiteReader.Failure(code: SQLITE_BUSY)) {
            _ = try ReadOnlySQLiteReader(url: database, lockTimeout: 10)
        }
    }

    @Test func aDatabaseThatCannotBeReadIsNotMistakenForAnEmptyOne() throws {
        let folder = try Folder()
        defer { folder.remove() }
        try Data(repeating: 7, count: 8_192).write(to: folder.url.appending(path: "flow.sqlite"))
        for source in [folder.url, folder.url.appending(path: "flow.sqlite")] {
            #expect(throws: CompetitorMigrationError.unreadableSource) {
                try CompetitorMigrationImporter.importHistory(from: .wisprFlow, at: source)
            }
            #expect(throws: CompetitorMigrationError.unreadableSource) {
                try CompetitorMigrationImporter.importVocabulary(from: .wisprFlow, at: source)
            }
        }

        // What the other files hold is imported, and the count says that something is missing.
        try folder.write("history.json", #"[{"transcript":"found","timestamp":1764600000}]"#)
        try folder.write("old-history.json", "[{")
        let payload = try CompetitorMigrationImporter.importHistory(from: .wisprFlow, at: folder.url)
        #expect(payload.records.map(\.transcript) == ["found"])
        #expect(payload.unreadableFiles == 2)

        let empty = try Folder()
        defer { empty.remove() }
        try empty.database("flow.sqlite", "CREATE TABLE History (asrText TEXT, timestamp INTEGER);")
        #expect(throws: CompetitorMigrationError.nothingToImport) {
            try CompetitorMigrationImporter.importHistory(from: .wisprFlow, at: empty.url)
        }
        #expect(throws: CompetitorMigrationError.nothingToImport) {
            try CompetitorMigrationImporter.importVocabulary(from: .wisprFlow, at: empty.url)
        }
    }

    @Test func aFolderOrFileThatCannotBeReadIsReportedAsSuch() throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.write("words.json", "{")
        let file = folder.url.appending(path: "words.json")
        #expect(throws: CompetitorMigrationError.unreadableSource) {
            try CompetitorMigrationImporter.importVocabulary(from: .typeless, at: file)
        }
        #expect(throws: CompetitorMigrationError.unreadableSource) {
            try CompetitorMigrationImporter.importHistory(from: .typeless, at: file)
        }
        // In a folder, a JSON file may belong to anything.
        #expect(throws: CompetitorMigrationError.nothingToImport) {
            try CompetitorMigrationImporter.importVocabulary(from: .typeless, at: folder.url)
        }

        try folder.setPermissions(0o000)
        #expect(throws: CompetitorMigrationError.unreadableSource) {
            try CompetitorMigrationImporter.importVocabulary(from: .typeless, at: folder.url)
        }
        #expect(throws: CompetitorMigrationError.unreadableSource) {
            try CompetitorMigrationImporter.importHistory(from: .typeless, at: folder.url)
        }
    }

    // MARK: - Dates

    /// Each with its distance in seconds from 2025-07-10T12:34:56Z.
    private static let timestamps: [(text: String, offset: Double)] = [
        ("2025-07-10 12:34:56.789 +00:00", 0.789),
        ("2025-07-10 12:34:56 +00:00", 0),
        ("2025-07-10 12:34:56.789+00:00", 0.789),
        ("2025-07-10 09:34:56.789 -03:00", 0.789),
        ("2025-07-10 18:04:56 +0530", 0),
        ("2025-07-10 14:34:56+02", 0),
        ("2025-07-10T12:34:56.789", 0.789),
        ("2025-07-10T12:34:56", 0),
        ("2025-07-10T12:34:56Z", 0),
        ("2025-07-10T12:34:56.789Z", 0.789),
        ("2025-07-10T12:34:56.789123+00:00", 0.789123),
        ("2025-07-10T14:34:56.789+02:00", 0.789),
        ("2025-07-10 12:34:56", 0),
        ("2025-07-10 12:34:56.789", 0.789),
        ("2025-07-10 12:34:56 UTC", 0),
        ("2025-07-10 12:34:56.789 UTC", 0.789),
        ("2025/07/10 12:34:56", 0),
        ("2025-07-10T12:34Z", -56),
        ("2025-07-10", -45_296),
        ("  2025-07-10T12:34:56Z\n", 0),
        ("1752150896", 0),
        ("1752150896.789", 0.789),
        ("1752150896789", 0.789),
        ("1752150896789123", 0.789123),
        ("1752150896789123456", 0.789123),
    ]

    @Test(arguments: timestamps)
    func readsEveryTimestampFormat(text: String, offset: Double) throws {
        let date = try #require(CompetitorMigrationImporter.parseDate(text))
        #expect(abs(date.timeIntervalSince1970 - 1_752_150_896 - offset) < 0.000_01)
    }

    @Test(arguments: [
        "", " ", "0", "4.2", "-1752150896", "1970-01-01T00:00:00Z", "12:34:56", "yesterday", "nan", "inf",
        "2025-13-10T12:34:56Z", "2025-02-30", "2025-07-10T25:00:00Z", "2025-07-10T12:34:56 +", "2025-07-10 and more",
    ])
    func refusesWhatIsNotADictationDate(text: String) {
        #expect(CompetitorMigrationImporter.parseDate(text) == nil)
    }

    @Test func entriesWithoutAReadableDateAreCountedNotDatedToNineteenSeventy() throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.database("flow.sqlite", """
            CREATE TABLE History (id TEXT, asrText TEXT, timestamp TEXT);
            INSERT INTO History VALUES
                ('1', 'spaced offset', '2025-07-10 12:34:56.789 +00:00'), ('2', 'no zone', '2025-07-10T12:34:55.789'),
                ('3', 'no date', NULL), ('4', 'not a date', 'soon'), ('5', 'zero', '0'), ('6', '  ', '2025-07-10');
            """)
        try folder.write("history.json", """
            [{"transcript":"dated","datetime":"2025-07-10 12:34:54 +00:00"},{"transcript":"undated"},
             {"transcript":"unreadable first","datetime":"soon","timestamp":1752150893}]
            """)
        try folder.write("recordings/1752150892/meta.json", #"{"rawResult":"recorded","datetime":"2025-07-10T12:34:52"}"#)
        try folder.write("recordings/1752150891/meta.json", #"{"rawResult":"recorded without a date"}"#)

        let payload = try CompetitorMigrationImporter.importHistory(from: .superwhisper, at: folder.url)
        #expect(payload.records.map(\.transcript) == ["spaced offset", "no zone", "dated", "unreadable first", "recorded"])
        #expect(payload.skippedEntries == 6)

        try folder.write("undated/history.json", #"[{"transcript":"undated"}]"#)
        #expect(throws: CompetitorMigrationError.nothingToImport) {
            try CompetitorMigrationImporter.importHistory(from: .superwhisper, at: folder.url.appending(path: "undated"))
        }
    }

    // MARK: - Helpers

    private struct Folder {
        private let root = FileManager.default.temporaryDirectory.appending(
            path: testDomainName("SyrupCompetitorSource"), directoryHint: .isDirectory
        )
        let url: URL

        init(_ name: String = "app") throws {
            url = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        func remove() {
            try? setPermissions(0o700)
            try? FileManager.default.removeItem(at: root)
        }

        func write(_ name: String, _ text: String) throws {
            let file = url.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }

        @discardableResult
        func database(_ name: String, _ sql: String) throws -> URL {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            return try database(name, sql, keepingOpen: &connection)
        }

        @discardableResult
        func database(_ name: String, _ sql: String, keepingOpen connection: inout OpaquePointer?) throws -> URL {
            let file = url.appending(path: name)
            try #require(sqlite3_open(file.path(percentEncoded: false), &connection) == SQLITE_OK)
            // Apple's SQLite otherwise leaves the write-ahead files behind; the one in Electron apps does not.
            var keepsFiles: Int32 = 0
            sqlite3_file_control(connection, "main", SQLITE_FCNTL_PERSIST_WAL, &keepsFiles)
            try #require(sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK, "\(String(cString: sqlite3_errmsg(connection)))")
            return file
        }

        func contents() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).sorted()
        }

        func setChanged(_ name: String, _ date: Date) throws {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.appending(path: name).path(percentEncoded: false))
        }

        func setPermissions(_ permissions: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path(percentEncoded: false))
        }
    }
}
