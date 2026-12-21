import Foundation
import SQLite3
import Testing
@testable import Syrup

@MainActor
struct CompetitorMigrationTests {
    @Test func detectsInstalledCompetitorAppsAcrossStandardDirectories() throws {
        let home = try makeTemporaryDirectory(prefix: "SyrupDetectHome")
        defer { try? FileManager.default.removeItem(at: home) }

        // Superwhisper under ~/superwhisper/settings/settings.json
        let swSettings = home.appending(path: "superwhisper/settings", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: swSettings, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: swSettings.appending(path: "settings.json"))

        // Wispr Flow under ~/Library/Application Support/Wispr Flow/flow.sqlite
        let wisprDir = home.appending(path: "Library/Application Support/Wispr Flow", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: wisprDir, withIntermediateDirectories: true)
        try createSQLiteDB(at: wisprDir.appending(path: "flow.sqlite"), statements: [
            "CREATE TABLE History (transcriptEntityId TEXT PRIMARY KEY, asrText TEXT);"
        ])

        // Empty Typeless folder (no data files) must NOT be detected.
        let typelessDir = home.appending(path: "Library/Application Support/Typeless", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: typelessDir, withIntermediateDirectories: true)

        // Unreadable Aqua Voice folder must NOT be detected.
        let aquaDir = home.appending(path: "Library/Application Support/Aqua Voice", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: aquaDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: aquaDir.path(percentEncoded: false))
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: aquaDir.path(percentEncoded: false))
        }

        let detected = CompetitorApp.detectInstalled(homeDirectory: home)
        #expect(detected.map(\.app) == [.superwhisper, .wisprFlow])
    }

    @Test func importsSuperwhisperVocabularyReplacementsAndTextOnlyHistoryIgnoringAudio() throws {
        let root = try makeTemporaryDirectory(prefix: "SyrupSuperwhisper")
        defer { try? FileManager.default.removeItem(at: root) }

        let settingsDir = root.appending(path: "settings", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: settingsDir, withIntermediateDirectories: true)
        let settingsJSON = """
        {
          "vocabulary": ["Kubernetes", "PostgreSQL", "   "],
          "replacements": [
            {"original": "by the way", "replacement": "BTW"},
            {"original": "syrup app", "replacement": "Syrup"}
          ]
        }
        """
        try Data(settingsJSON.utf8).write(to: settingsDir.appending(path: "settings.json"))

        let rec1 = root.appending(path: "recordings/2026-12-01-a", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rec1, withIntermediateDirectories: true)
        let meta1 = """
        {
          "id": "sw-1",
          "datetime": "2026-12-01T14:30:00Z",
          "rawResult": "hello world raw",
          "llmResult": "Hello, world.",
          "duration": 4.2
        }
        """
        try Data(meta1.utf8).write(to: rec1.appending(path: "meta.json"))
        let dummyAudioURL = rec1.appending(path: "output.wav")
        let dummyAudioBytes = Data("RIFF_FAKE_AUDIO_NEVER_COPIED".utf8)
        try dummyAudioBytes.write(to: dummyAudioURL)

        let vocabPayload = try CompetitorMigrationImporter.importVocabulary(from: .superwhisper, at: root)
        #expect(vocabPayload.terms.map(\.term) == ["Kubernetes", "PostgreSQL"])
        #expect(vocabPayload.replacements == [
            Correction(heard: "by the way", replacement: "BTW"),
            Correction(heard: "syrup app", replacement: "Syrup"),
        ])

        let settings = makeTestSettings()
        let firstApply = try settings.applyGlossaryImport(vocabPayload)
        #expect(firstApply.addedTerms == 2)
        #expect(firstApply.addedReplacements == 2)
        // Re-importing is idempotent.
        let secondApply = try settings.applyGlossaryImport(vocabPayload)
        #expect(secondApply.addedTerms == 0)
        #expect(secondApply.addedReplacements == 0)

        let historyPayload = try CompetitorMigrationImporter.importHistory(from: .superwhisper, at: root)
        #expect(historyPayload.records.count == 1)
        let record = try #require(historyPayload.records.first)
        #expect(record.transcript == "hello world raw")
        #expect(record.output == "Hello, world.")
        #expect(record.promptSent == nil)
        #expect(record.isFileTranscription == false)
        #expect(record.duration == 4.2)
        // Dummy audio file untouched.
        #expect(try Data(contentsOf: dummyAudioURL) == dummyAudioBytes)
    }

    @Test func importsWisprFlowSQLiteIgnoringBlobAudioAndScrapedTextboxContents() throws {
        let root = try makeTemporaryDirectory(prefix: "SyrupWispr")
        defer { try? FileManager.default.removeItem(at: root) }

        let dbURL = root.appending(path: "flow.sqlite")
        try createSQLiteDB(at: dbURL, statements: [
            """
            CREATE TABLE History (
                transcriptEntityId TEXT PRIMARY KEY,
                asrText TEXT,
                formattedText TEXT,
                editedText TEXT,
                textboxContents TEXT,
                audio BLOB,
                timestamp INTEGER
            );
            """,
            """
            INSERT INTO History VALUES (
                'wf-001',
                'deploy kubernetes now',
                'Deploy Kubernetes now.',
                'Deploy Kubernetes immediately.',
                'SECRET_SCRAPED_WINDOW_CONTEXT',
                X'DEADBEEF',
                1764600000000
            );
            """,
            """
            INSERT INTO History VALUES (
                'wf-002',
                'plain verbatim note',
                'plain verbatim note',
                NULL,
                'OTHER_WINDOW_TEXT',
                X'CAFEBABE',
                1764603600000
            );
            """,
            "CREATE TABLE Dictionary (word TEXT, aliases TEXT);",
            "INSERT INTO Dictionary VALUES ('Anthropic', 'an tropic, anthropick; an-tropic\nanthropik');",
            "CREATE TABLE Snippets (trigger TEXT, expansion TEXT);",
            "INSERT INTO Snippets VALUES ('my email', 'hello@example.com');",
        ])

        let vocab = try CompetitorMigrationImporter.importVocabulary(from: .wisprFlow, at: root)
        #expect(vocab.terms == [ImportedTerm(term: "Anthropic", mishearings: ["an tropic", "anthropick", "an-tropic", "anthropik"])])
        #expect(vocab.replacements == [Correction(heard: "my email", replacement: "hello@example.com")])

        let history = try CompetitorMigrationImporter.importHistory(from: .wisprFlow, at: root)
        #expect(history.records.count == 2)
        // Sorted newest-first: wf-002 (1764603600) before wf-001 (1764600000).
        #expect(history.records[0].transcript == "plain verbatim note")
        #expect(history.records[0].isTranscribeOnly == true)
        #expect(history.records[1].transcript == "deploy kubernetes now")
        #expect(history.records[1].output == "Deploy Kubernetes immediately.")
        #expect(history.records[1].promptSent == nil)

        // Ensure scraped textbox contents never leaked into any field of the imported records.
        let encoded = String(decoding: try JSONEncoder().encode(history.records), as: UTF8.self)
        #expect(encoded.contains("SECRET_SCRAPED_WINDOW_CONTEXT") == false)
        #expect(encoded.contains("OTHER_WINDOW_TEXT") == false)
    }

    @Test func importsTypelessAquaAndWillowFixturesAndDeduplicatesInHistoryStore() async throws {
        let root = try makeTemporaryDirectory(prefix: "SyrupOtherApps")
        defer { try? FileManager.default.removeItem(at: root) }

        // Typeless SQLite DB + JSON dictionary.
        let typelessDir = root.appending(path: "typeless", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: typelessDir, withIntermediateDirectories: true)
        try createSQLiteDB(at: typelessDir.appending(path: "typeless.db"), statements: [
            "CREATE TABLE transcripts (id TEXT, raw_text TEXT, refined_text TEXT, focused_app_window_title TEXT, created_at TEXT);",
            "INSERT INTO transcripts VALUES ('t-1', 'check pr', 'Check the pull request.', 'Private Tab', '2026-12-10 09:00:00');",
        ])
        try Data(#"{"custom_words":["SwiftUI"],"auto_replace":{"omw":"On my way!"}}"#.utf8)
            .write(to: typelessDir.appending(path: "config.json"))

        let typelessVocab = try CompetitorMigrationImporter.importVocabulary(from: .typeless, at: typelessDir)
        #expect(typelessVocab.terms.map(\.term) == ["SwiftUI"])
        #expect(typelessVocab.replacements == [Correction(heard: "omw", replacement: "On my way!")])

        let typelessHistory = try CompetitorMigrationImporter.importHistory(from: .typeless, at: typelessDir)
        #expect(typelessHistory.records.count == 1)
        #expect(typelessHistory.records[0].output == "Check the pull request.")

        // Aqua Voice SQLite table with ONLY formatted_text (no raw or edited columns) + JSON fixture.
        let aquaDB = root.appending(path: "aqua.sqlite")
        try createSQLiteDB(at: aquaDB, statements: [
            "CREATE TABLE dictations (id TEXT, formatted_text TEXT, timestamp INTEGER);",
            "INSERT INTO dictations VALUES ('aq-sql-1', 'Formatted only entry.', 1765001000);",
        ])
        let aquaSQLHistory = try CompetitorMigrationImporter.importHistory(from: .aquaVoice, at: aquaDB)
        #expect(aquaSQLHistory.records.count == 1)
        #expect(aquaSQLHistory.records[0].transcript == "Formatted only entry.")

        let aquaFile = root.appending(path: "aqua-history.json")
        try Data(#"{"history":[{"id":"aq-1","transcript":"aqua test","output":"Aqua test.","timestamp":1765000000}]}"#.utf8)
            .write(to: aquaFile)
        // Exact-boundary JSON read succeeds at byte count == maximumBytes and rejects byte count > maximumBytes.
        let exactBytes = try Data(contentsOf: aquaFile).count
        #expect(CompetitorMigrationImporter.readBoundedJSON(from: aquaFile, maximumBytes: exactBytes) != nil)
        #expect(CompetitorMigrationImporter.readBoundedJSON(from: aquaFile, maximumBytes: exactBytes - 1) == nil)
        let aquaHistory = try CompetitorMigrationImporter.importHistory(from: .aquaVoice, at: aquaFile)
        #expect(aquaHistory.records.count == 1)
        #expect(aquaHistory.records[0].output == "Aqua test.")

        let willowDir = root.appending(path: "willow", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: willowDir, withIntermediateDirectories: true)
        try Data(#"{"dictionary":[{"word":"GraphQL","aliases":["graph cue el"]}]}"#.utf8)
            .write(to: willowDir.appending(path: "dictionary.json"))
        try Data(#"[{"id":"wl-1","transcript":"willow hello","output":"Willow hello.","timestamp":1765002000}]"#.utf8)
            .write(to: willowDir.appending(path: "history.json"))
        let willowVocab = try CompetitorMigrationImporter.importVocabulary(from: .willowVoice, at: willowDir)
        #expect(willowVocab.terms == [ImportedTerm(term: "GraphQL", mishearings: ["graph cue el"])])
        let willowHistory = try CompetitorMigrationImporter.importHistory(from: .willowVoice, at: willowDir)
        #expect(willowHistory.records.count == 1)
        #expect(willowHistory.records[0].output == "Willow hello.")

        // HistoryStore.importRecords respects persistence-off (memory-only) and deduplicates on re-import.
        let storeDir = try makeTemporaryDirectory(prefix: "SyrupHistStore")
        defer { try? FileManager.default.removeItem(at: storeDir) }

        let memoryStore = HistoryStore(
            capacity: 20,
            retentionDays: 0,
            persistenceEnabled: false,
            storageDirectory: storeDir
        )
        let first = memoryStore.importRecords(typelessHistory.records + aquaHistory.records)
        #expect(first == HistoryImportResult(added: 2, skippedDuplicates: 0, trimmedByLimits: 0))
        #expect(memoryStore.records.count == 2)
        #expect(memoryStore.isMemoryOnly(id: memoryStore.records[0].id) == true)
        #expect(FileManager.default.fileExists(atPath: storeDir.appending(path: "history.json").path(percentEncoded: false)) == false)

        // Second import skips all duplicates.
        let second = memoryStore.importRecords(typelessHistory.records + aquaHistory.records)
        #expect(second == HistoryImportResult(added: 0, skippedDuplicates: 2, trimmedByLimits: 0))

        // Persistence-on store writes imported text records to disk and reloads them cleanly.
        let persistentStore = HistoryStore(
            capacity: 20,
            retentionDays: 0,
            persistenceEnabled: true,
            storageDirectory: storeDir
        )
        let persisted = persistentStore.importRecords(typelessHistory.records)
        #expect(persisted.added == 1)
        await persistentStore.flush()
        let reloaded = HistoryStore(
            capacity: 20,
            retentionDays: 0,
            persistenceEnabled: true,
            storageDirectory: storeDir
        )
        #expect(reloaded.records.count == 1)
        #expect(reloaded.records[0].output == "Check the pull request.")
    }

    @Test func emptyOrUnreadableSourcesAndCopyFormattingBehaveCleanly() throws {
        let missingURL = FileManager.default.temporaryDirectory.appending(path: "SyrupMissing-\(UUID().uuidString)")
        #expect(throws: CompetitorMigrationError.unreadableSource) {
            _ = try CompetitorMigrationImporter.importVocabulary(from: .wisprFlow, at: missingURL)
        }
        #expect(throws: CompetitorMigrationError.unreadableSource) {
            _ = try CompetitorMigrationImporter.importHistory(from: .wisprFlow, at: missingURL)
        }

        let emptyDir = try makeTemporaryDirectory(prefix: "SyrupEmptyApp")
        defer { try? FileManager.default.removeItem(at: emptyDir) }
        #expect(throws: CompetitorMigrationError.nothingToImport) {
            _ = try CompetitorMigrationImporter.importVocabulary(from: .aquaVoice, at: emptyDir)
        }
        #expect(throws: CompetitorMigrationError.nothingToImport) {
            _ = try CompetitorMigrationImporter.importHistory(from: .aquaVoice, at: emptyDir)
        }

        // Copy helper checks.
        let vocabAlert = CompetitorMigrationCopy.vocabularyAlert(
            for: .wisprFlow,
            result: GlossaryImportResult(addedTerms: 3, updatedTerms: 1, existingTerms: 0, addedReplacements: 2, existingReplacements: 0, skippedRows: 0)
        )
        #expect(vocabAlert.title == "Imported from Wispr Flow")
        #expect(vocabAlert.message == "3 terms added, 1 term updated, 2 replacements added.")

        let historyAlert = CompetitorMigrationCopy.historyAlert(
            for: .superwhisper,
            result: HistoryImportResult(added: 5, skippedDuplicates: 1, trimmedByLimits: 0),
            persistsHistory: false
        )
        #expect(historyAlert.message.contains("audio is never copied"))
        #expect(historyAlert.message.contains("stay in memory"))
    }

    // MARK: - Helpers

    private func makeTemporaryDirectory(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func createSQLiteDB(at url: URL, statements: [String]) throws {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(url.path(percentEncoded: false), &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        #expect(rc == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }
        for sql in statements {
            let execRC = sqlite3_exec(db, sql, nil, nil, nil)
            #expect(execRC == SQLITE_OK)
        }
    }
}
