import CryptoKit
import Foundation

enum CompetitorMigrationError: Error, Equatable, Sendable {
    case unreadableSource
    case nothingToImport
}

struct CompetitorHistoryImportPayload: Equatable, Sendable {
    let app: CompetitorApp
    /// Newest first.
    let records: [DictationRecord]
    /// Entries without text, or without a date that could be read.
    let skippedEntries: Int
    /// History files that were found but could not be read, so their entries are missing.
    var unreadableFiles = 0
}

/// What an import finds, gathered across every file of its source before any limit applies.
private struct HistoryFindings {
    private(set) var records: [DictationRecord] = []
    private(set) var skippedEntries = 0
    var unreadableFiles = 0
    private var seenIDs: Set<UUID> = []

    /// Nil stands for an entry without text or without a readable date.
    mutating func add(_ record: DictationRecord?) {
        guard let record else {
            skippedEntries += 1
            return
        }
        if seenIDs.insert(record.id).inserted {
            records.append(record)
        }
    }
}

/// Read-only importer for vocabulary, replacements, and text-only dictation history from other
/// macOS dictation apps. Never writes to competitor directories, never reads or copies audio
/// files or SQLite blobs, never imports scraped window/textbox context, and never logs content.
enum CompetitorMigrationImporter {
    static let maximumJSONFileBytes = 16_777_216
    static let maximumJSONFiles = 50
    static let maximumSQLiteFiles = 10
    static let maximumRecordingMetaFiles = 5_000
    static let maximumRecordingMetaBytes = 2_097_152
    static let maximumHistoryRecords = 5_000

    private static let ignoredAudioExtensions: Set<String> = [
        "wav", "mp3", "m4a", "aac", "flac", "ogg", "opus", "caf", "aiff", "aifc", "mp4", "mov", "webm",
    ]

    // MARK: - Vocabulary & Replacements (E4)

    static func importVocabulary(
        from app: CompetitorApp,
        at sourceURL: URL,
        fileManager: FileManager = .default
    ) throws -> GlossaryImport.Payload {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceURL.path(percentEncoded: false), isDirectory: &isDirectory) else {
            throw CompetitorMigrationError.unreadableSource
        }

        var rawTerms: [ImportedTerm] = []
        var rawReplacements: [Correction] = []
        var skipped = 0
        var hasUnreadableDatabase = false
        func readDatabase(_ url: URL) {
            do {
                try extractVocabularyFromSQLite(url: url, terms: &rawTerms, replacements: &rawReplacements)
            } catch {
                hasUnreadableDatabase = true
            }
        }

        if isDirectory.boolValue == false {
            let ext = sourceURL.pathExtension.lowercased()
            guard ignoredAudioExtensions.contains(ext) == false else {
                throw CompetitorMigrationError.nothingToImport
            }
            if ["sqlite", "sqlite3", "db"].contains(ext) {
                readDatabase(sourceURL)
            } else if ext == "csv" || ext == "tsv" || ext == "txt" {
                let parsed = try GlossaryImport.parse(fileAt: sourceURL)
                rawTerms.append(contentsOf: parsed.terms)
                rawReplacements.append(contentsOf: parsed.replacements)
                skipped += parsed.skippedRows
            } else if ext == "json" {
                try extractVocabularyFromJSONFile(url: sourceURL, terms: &rawTerms, replacements: &rawReplacements)
            } else {
                throw CompetitorMigrationError.unreadableSource
            }
        } else {
            let files = try discoverFiles(in: sourceURL, maxDepth: 2, fileManager: fileManager)
            for sqliteURL in files.sqlite.prefix(maximumSQLiteFiles) {
                readDatabase(sqliteURL)
            }
            for jsonURL in files.json.prefix(maximumJSONFiles) {
                // Skip individual recording metadata files when importing vocabulary.
                if jsonURL.lastPathComponent.lowercased() == "meta.json" {
                    continue
                }
                // Any other JSON file may be here, so one that cannot be read says nothing about vocabulary.
                try? extractVocabularyFromJSONFile(url: jsonURL, terms: &rawTerms, replacements: &rawReplacements)
            }
        }

        let normalized = normalizeVocabulary(
            terms: rawTerms,
            replacements: rawReplacements,
            skipped: skipped
        )
        guard normalized.terms.isEmpty == false || normalized.replacements.isEmpty == false else {
            throw hasUnreadableDatabase ? CompetitorMigrationError.unreadableSource : .nothingToImport
        }
        return normalized
    }

    // MARK: - Text-Only History (H7)

    static func importHistory(
        from app: CompetitorApp,
        at sourceURL: URL,
        limit: Int = maximumHistoryRecords,
        fileManager: FileManager = .default
    ) throws -> CompetitorHistoryImportPayload {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceURL.path(percentEncoded: false), isDirectory: &isDirectory) else {
            throw CompetitorMigrationError.unreadableSource
        }

        var found = HistoryFindings()
        func readDatabase(_ url: URL) {
            do {
                try extractHistoryFromSQLite(app: app, url: url, limit: limit, into: &found)
            } catch {
                found.unreadableFiles += 1
            }
        }

        if isDirectory.boolValue == false {
            let ext = sourceURL.pathExtension.lowercased()
            guard ignoredAudioExtensions.contains(ext) == false else {
                throw CompetitorMigrationError.nothingToImport
            }
            if ["sqlite", "sqlite3", "db"].contains(ext) {
                readDatabase(sourceURL)
            } else if ext == "json" {
                extractHistoryFromJSONFile(app: app, url: sourceURL, into: &found)
            } else {
                throw CompetitorMigrationError.unreadableSource
            }
        } else {
            // 1. Superwhisper recordings/*/meta.json layout (audio files strictly ignored).
            let recordingsDir = sourceURL.appending(path: "recordings", directoryHint: .isDirectory)
            if directoryExists(recordingsDir, fileManager: fileManager) {
                extractSuperwhisperRecordings(
                    app: app,
                    recordingsDirectory: recordingsDir,
                    fileManager: fileManager,
                    into: &found
                )
            }

            // 2. SQLite databases and top-level/nested history JSON files.
            let files = try discoverFiles(in: sourceURL, maxDepth: 2, fileManager: fileManager)
            for sqliteURL in files.sqlite.prefix(maximumSQLiteFiles) {
                readDatabase(sqliteURL)
            }
            for jsonURL in newestFirst(files.json.filter(mayHoldHistory)).prefix(maximumJSONFiles) {
                extractHistoryFromJSONFile(app: app, url: jsonURL, into: &found)
            }
        }

        guard found.records.isEmpty == false else {
            throw found.unreadableFiles > 0 ? CompetitorMigrationError.unreadableSource : .nothingToImport
        }
        let records = found.records.sorted { $0.finishedAt > $1.finishedAt }.prefix(limit)
        return CompetitorHistoryImportPayload(
            app: app,
            records: Array(records),
            skippedEntries: found.skippedEntries,
            unreadableFiles: found.unreadableFiles
        )
    }

    // MARK: - File Discovery

    private static func discoverFiles(
        in rootURL: URL,
        maxDepth: Int,
        fileManager: FileManager
    ) throws -> (sqlite: [URL], json: [URL]) {
        var sqliteFiles: [URL] = []
        var jsonFiles: [URL] = []
        var queue: [(url: URL, depth: Int)] = [(rootURL, 0)]
        var head = 0

        while head < queue.count {
            let current = queue[head]
            head += 1
            guard let entries = try? fileManager.contentsOfDirectory(
                at: current.url,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                if current.depth == 0 { throw CompetitorMigrationError.unreadableSource }
                continue
            }
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values?.isDirectory == true {
                    let dirName = entry.lastPathComponent.lowercased()
                    // Never recurse into recordings/ caches/ models/ here (recordings is handled separately).
                    if current.depth < maxDepth,
                       ["recordings", "models", "cache", "caches", "logs", "gpuCache"].contains(dirName) == false {
                        queue.append((entry, current.depth + 1))
                    }
                    continue
                }
                guard values?.isRegularFile == true else { continue }
                let ext = entry.pathExtension.lowercased()
                if ignoredAudioExtensions.contains(ext) {
                    continue
                }
                if ["sqlite", "sqlite3", "db"].contains(ext) {
                    sqliteFiles.append(entry)
                } else if ext == "json" {
                    jsonFiles.append(entry)
                }
            }
        }
        return (sqliteFiles, jsonFiles)
    }

    private static func mayHoldHistory(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name != "meta.json"
            && ["history", "transcript", "dictation", "recording"].contains(where: name.contains)
    }

    /// Last changed first, so the file cap drops the oldest of an app that writes a file per day.
    private static func newestFirst(_ files: [URL]) -> [URL] {
        files
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate) }
            .sorted { ($0.1 ?? .distantPast) > ($1.1 ?? .distantPast) }
            .map(\.0)
    }

    private static func directoryExists(_ url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    // MARK: - SQLite Vocabulary Extraction

    private static func extractVocabularyFromSQLite(
        url: URL,
        terms: inout [ImportedTerm],
        replacements: inout [Correction]
    ) throws {
        let reader = try ReadOnlySQLiteReader(url: url)
        for table in try reader.tableNames() {
            let lowerTable = table.lowercased()
            let cols = try reader.columns(of: table)
            let byLower = Dictionary(cols.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })

            if lowerTable.contains("snippet") || lowerTable.contains("replace") || lowerTable.contains("shortcut") {
                let fromCol = firstColumn(in: byLower, matching: ["trigger", "original", "from", "spoken", "find", "shortcut", "phrase", "key", "source", "cue"])
                let toCol = firstColumn(in: byLower, matching: ["expansion", "replacement", "to", "replace", "content", "target", "text", "value", "output"])
                if let fromCol, let toCol, fromCol != toCol {
                    let rows = try reader.readRows(from: table, columns: [fromCol, toCol], limit: GlossaryImport.maximumRecords)
                    for row in rows {
                        if let from = row[fromCol], let to = row[toCol] {
                            replacements.append(Correction(heard: from, replacement: to))
                        }
                    }
                    continue
                }
            }

            if lowerTable.contains("dict") || lowerTable.contains("vocab") || lowerTable.contains("word") || lowerTable.contains("term") {
                let fromCol = firstColumn(in: byLower, matching: ["original", "from", "spoken", "mishearing", "find", "trigger"])
                let toCol = firstColumn(in: byLower, matching: ["replacement", "to", "replace", "expansion", "corrected"])
                if let fromCol, let toCol, fromCol != toCol {
                    let rows = try reader.readRows(from: table, columns: [fromCol, toCol], limit: GlossaryImport.maximumRecords)
                    for row in rows {
                        if let from = row[fromCol], let to = row[toCol],
                           from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                           to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                            replacements.append(Correction(heard: from, replacement: to))
                            terms.append(ImportedTerm(term: to, mishearings: [from]))
                        }
                    }
                    continue
                }
                if let wordCol = firstColumn(in: byLower, matching: ["word", "term", "phrase", "spelling", "text", "value", "name"]) {
                    let aliasCol = firstColumn(in: byLower, matching: ["mishearings", "aliases", "soundslike", "sounds_like", "spoken", "variants"])
                    let selectCols = aliasCol.map { [wordCol, $0] } ?? [wordCol]
                    let rows = try reader.readRows(from: table, columns: selectCols, limit: GlossaryImport.maximumRecords)
                    for row in rows {
                        if let word = row[wordCol] {
                            let aliases = aliasCol.flatMap { row[$0] }.map(splitAliasList) ?? []
                            terms.append(ImportedTerm(term: word, mishearings: aliases))
                        }
                    }
                }
            }
        }
    }

    // MARK: - JSON Vocabulary Extraction

    private static func extractVocabularyFromJSONFile(
        url: URL,
        terms: inout [ImportedTerm],
        replacements: inout [Correction]
    ) throws {
        guard let json = readBoundedJSON(from: url, maximumBytes: maximumJSONFileBytes) else {
            throw CompetitorMigrationError.unreadableSource
        }
        let fileHint = url.deletingPathExtension().lastPathComponent.lowercased()
        extractVocabulary(fromJSON: json, keyHint: fileHint, depth: 0, terms: &terms, replacements: &replacements)
    }

    private static func extractVocabulary(
        fromJSON value: Any,
        keyHint: String,
        depth: Int,
        terms: inout [ImportedTerm],
        replacements: inout [Correction]
    ) {
        guard depth <= 5 else { return }

        if let dict = value as? [String: Any] {
            for (rawKey, child) in dict {
                let key = rawKey.lowercased()
                if isReplacementKey(key) {
                    parseReplacementContainer(child, into: &replacements)
                } else if isVocabularyKey(key) {
                    parseVocabularyContainer(child, into: &terms, replacements: &replacements)
                } else if child is [String: Any] {
                    extractVocabulary(fromJSON: child, keyHint: key, depth: depth + 1, terms: &terms, replacements: &replacements)
                }
            }
            return
        }

        if let array = value as? [Any] {
            if isReplacementKey(keyHint) {
                parseReplacementContainer(array, into: &replacements)
            } else if isVocabularyKey(keyHint) {
                parseVocabularyContainer(array, into: &terms, replacements: &replacements)
            }
        }
    }

    private static func isVocabularyKey(_ key: String) -> Bool {
        [
            "vocabulary", "customvocabulary", "custom_vocabulary",
            "dictionary", "personaldictionary", "personal_dictionary",
            "words", "customwords", "custom_words", "terms",
        ].contains(key)
    }

    private static func isReplacementKey(_ key: String) -> Bool {
        [
            "replacements", "wordreplacements", "word_replacements",
            "textreplacements", "text_replacements", "snippets",
            "autoreplace", "auto_replace", "voice_snippets", "voicesnippets",
        ].contains(key)
    }

    private static func parseVocabularyContainer(
        _ value: Any,
        into terms: inout [ImportedTerm],
        replacements: inout [Correction]
    ) {
        if let strings = value as? [String] {
            for entry in strings {
                terms.append(ImportedTerm(term: entry))
            }
            return
        }
        if let objects = value as? [[String: Any]] {
            for obj in objects {
                let lower = lowercasedKeys(obj)
                if let from = firstString(in: lower, keys: ["original", "from", "trigger", "find", "spoken"]),
                   let to = firstString(in: lower, keys: ["replacement", "to", "expansion", "replace", "corrected"]) {
                    replacements.append(Correction(heard: from, replacement: to))
                    terms.append(ImportedTerm(term: to, mishearings: [from]))
                    continue
                }
                if let word = firstString(in: lower, keys: ["word", "term", "text", "phrase", "value", "spelling"]) {
                    var aliases: [String] = []
                    for aliasKey in ["mishearings", "aliases", "soundslike", "sounds_like", "variants"] {
                        if let list = lower[aliasKey] as? [String] {
                            aliases.append(contentsOf: list)
                        } else if let str = lower[aliasKey] as? String {
                            aliases.append(contentsOf: splitAliasList(str))
                        }
                    }
                    terms.append(ImportedTerm(term: word, mishearings: aliases))
                }
            }
        }
    }

    private static func parseReplacementContainer(
        _ value: Any,
        into replacements: inout [Correction]
    ) {
        if let map = value as? [String: String] {
            for (from, to) in map.sorted(by: { $0.key < $1.key }) {
                replacements.append(Correction(heard: from, replacement: to))
            }
            return
        }
        if let objects = value as? [[String: Any]] {
            for obj in objects {
                let lower = lowercasedKeys(obj)
                if let from = firstString(in: lower, keys: ["original", "from", "trigger", "find", "spoken", "shortcut", "source", "key", "cue"]),
                   let to = firstString(in: lower, keys: ["replacement", "to", "expansion", "replace", "content", "value", "target", "output", "text"]) {
                    replacements.append(Correction(heard: from, replacement: to))
                }
            }
        }
    }

    private static func normalizeVocabulary(
        terms: [ImportedTerm],
        replacements: [Correction],
        skipped: Int
    ) -> GlossaryImport.Payload {
        var cleanTerms: [ImportedTerm] = []
        var cleanReplacements: [Correction] = []
        var skippedCount = skipped

        for item in terms {
            let trimmed = item.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false, trimmed.count <= GlossaryImport.maximumPhraseLength else {
                skippedCount += 1
                continue
            }
            let mishearings = item.mishearings
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.isEmpty == false && $0.count <= GlossaryImport.maximumPhraseLength }
            cleanTerms.append(ImportedTerm(term: trimmed, mishearings: mishearings))
            if cleanTerms.count >= GlossaryImport.maximumRecords {
                break
            }
        }

        for item in replacements {
            let heard = item.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = item.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard heard.isEmpty == false,
                  replacement.isEmpty == false,
                  heard.count <= GlossaryImport.maximumPhraseLength,
                  replacement.count <= GlossaryImport.maximumPhraseLength
            else {
                skippedCount += 1
                continue
            }
            cleanReplacements.append(Correction(heard: heard, replacement: replacement))
            if cleanReplacements.count >= GlossaryImport.maximumRecords {
                break
            }
        }

        return GlossaryImport.Payload(
            terms: cleanTerms,
            replacements: cleanReplacements,
            skippedRows: skippedCount
        )
    }

    // MARK: - Superwhisper Recordings Extraction (Text-Only, Audio Ignored)

    private static func extractSuperwhisperRecordings(
        app: CompetitorApp,
        recordingsDirectory: URL,
        fileManager: FileManager,
        into found: inout HistoryFindings
    ) {
        guard let folders = try? fileManager.contentsOfDirectory(
            at: recordingsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            found.unreadableFiles += 1
            return
        }
        var metaInspected = 0
        for folder in folders.sorted(using: KeyPathComparator(\.lastPathComponent, order: .reverse)) {
            guard metaInspected < maximumRecordingMetaFiles else { break }
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                continue
            }
            let metaURL = folder.appending(path: "meta.json")
            guard fileManager.fileExists(atPath: metaURL.path(percentEncoded: false)) else {
                continue
            }
            metaInspected += 1
            let object = readBoundedJSON(from: metaURL, maximumBytes: maximumRecordingMetaBytes) as? [String: Any]
            found.add(object.flatMap { recordFromDictionary($0, app: app, fallbackID: folder.lastPathComponent) })
        }
    }

    // MARK: - SQLite History Extraction (Text-Only, Context & Blobs Ignored)

    private static func extractHistoryFromSQLite(
        app: CompetitorApp,
        url: URL,
        limit: Int,
        into found: inout HistoryFindings
    ) throws {
        let reader = try ReadOnlySQLiteReader(url: url)
        for table in try reader.tableNames() {
            let lowerTable = table.lowercased()
            guard lowerTable.contains("history")
                    || lowerTable.contains("transcript")
                    || lowerTable.contains("dictation")
                    || lowerTable.contains("recording")
                    || lowerTable.contains("utterance")
            else {
                continue
            }
            let cols = try reader.columns(of: table)
            let byLower = Dictionary(cols.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })

            let idCol = firstColumn(in: byLower, matching: ["transcriptentityid", "entity_id", "uuid", "record_id", "id"])
            let rawCol = firstColumn(in: byLower, matching: ["asrtext", "asr_text", "rawresult", "raw_result", "raw_transcript", "raw_text", "transcript", "original_text", "spoken_text", "input_text"])
            let editedCol = firstColumn(in: byLower, matching: ["editedtext", "edited_text"])
            let formattedCol = firstColumn(in: byLower, matching: ["formattedtext", "formatted_text", "llmresult", "llm_result", "refined_text", "polished_text", "output_text", "result", "final_text", "text", "content"])
            let timeCol = firstColumn(in: byLower, matching: ["timestamp", "created_at", "createdat", "datetime", "finished_at", "recorded_at", "date", "updated_at"])
            let durationCol = firstColumn(in: byLower, matching: ["duration", "duration_seconds", "audio_duration"])

            guard rawCol != nil || formattedCol != nil || editedCol != nil else { continue }
            let selectCols = [idCol, rawCol, editedCol, formattedCol, timeCol, durationCol].compactMap { $0 }
            let uniqueCols = Array(NSOrderedSet(array: selectCols)) as? [String] ?? selectCols

            let rows = try reader.readRows(from: table, columns: uniqueCols, order: .newestFirst(by: timeCol), limit: limit)
            for row in rows {
                let rawText = rawCol.flatMap { row[$0] }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let editedText = editedCol.flatMap { row[$0] }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let formattedText = formattedCol.flatMap { row[$0] }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let finalOutput = editedText.isEmpty == false ? editedText : (formattedText.isEmpty == false ? formattedText : rawText)
                let transcript = rawText.isEmpty == false ? rawText : finalOutput

                guard transcript.isEmpty == false,
                      let finishedAt = timeCol.flatMap({ row[$0] }).flatMap(parseDate)
                else {
                    found.add(nil)
                    continue
                }

                let duration = durationCol.flatMap { row[$0] }.flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil }
                let sourceID = idCol.flatMap { row[$0] }

                found.add(makeImportedRecord(
                    app: app,
                    sourceID: sourceID,
                    finishedAt: finishedAt,
                    transcript: transcript,
                    output: finalOutput,
                    duration: duration
                ))
            }
        }
    }

    // MARK: - JSON History Extraction

    private static func extractHistoryFromJSONFile(
        app: CompetitorApp,
        url: URL,
        into found: inout HistoryFindings
    ) {
        guard let json = readBoundedJSON(from: url, maximumBytes: maximumJSONFileBytes) else {
            found.unreadableFiles += 1
            return
        }
        if let dict = json as? [String: Any] {
            for key in ["history", "records", "transcripts", "dictations", "recordings", "items"] {
                if let items = dict[key] as? [[String: Any]] {
                    for item in items {
                        found.add(recordFromDictionary(item, app: app, fallbackID: nil))
                    }
                    return
                }
            }
            if let single = recordFromDictionary(dict, app: app, fallbackID: url.deletingPathExtension().lastPathComponent) {
                found.add(single)
            }
        } else if let items = json as? [[String: Any]] {
            for item in items {
                found.add(recordFromDictionary(item, app: app, fallbackID: nil))
            }
        }
    }

    /// Nil when the entry has no text or no date that can be read.
    private static func recordFromDictionary(
        _ object: [String: Any],
        app: CompetitorApp,
        fallbackID: String?
    ) -> DictationRecord? {
        let lower = lowercasedKeys(object)
        let rawText = firstString(in: lower, keys: ["rawresult", "raw_result", "rawtranscript", "raw_transcript", "asrtext", "asr_text", "transcript", "original_text", "spoken_text"]) ?? ""
        let editedText = firstString(in: lower, keys: ["editedtext", "edited_text"]) ?? ""
        let formattedText = firstString(in: lower, keys: ["llmresult", "llm_result", "formattedresult", "formatted_result", "formattedtext", "formatted_text", "result", "output", "output_text", "text", "content"]) ?? ""

        let finalOutput = editedText.isEmpty == false ? editedText : (formattedText.isEmpty == false ? formattedText : rawText)
        let transcript = rawText.isEmpty == false ? rawText : finalOutput
        guard transcript.isEmpty == false,
              let finishedAt = firstDate(in: lower, keys: ["datetime", "timestamp", "createdat", "created_at", "finishedat", "finished_at", "date"])
        else { return nil }

        let duration = firstDuration(in: lower, keys: ["duration", "duration_seconds", "audioduration"])
        let sourceID = firstString(in: lower, keys: ["id", "uuid", "transcriptentityid", "entity_id"]) ?? fallbackID

        return makeImportedRecord(
            app: app,
            sourceID: sourceID,
            finishedAt: finishedAt,
            transcript: transcript,
            output: finalOutput,
            duration: duration
        )
    }

    private static func makeImportedRecord(
        app: CompetitorApp,
        sourceID: String?,
        finishedAt: Date,
        transcript: String,
        output: String,
        duration: TimeInterval?
    ) -> DictationRecord {
        let id = deterministicID(
            app: app,
            sourceID: sourceID,
            finishedAt: finishedAt,
            transcript: transcript,
            output: output
        )
        let isVerbatim = output == transcript
        let label = "Imported from \(app.displayName)"
        let transformation: TransformationSnapshot = isVerbatim
            ? .contextual(workflowName: label, instruction: "")
            : .custom(workflowName: label, instruction: "")
        return DictationRecord(
            id: id,
            finishedAt: finishedAt,
            transcript: transcript,
            output: output,
            transformation: transformation,
            outcome: .success,
            provider: nil,
            duration: duration,
            isTranscribeOnly: isVerbatim,
            promptSent: nil
        )
    }

    static func deterministicID(
        app: CompetitorApp,
        sourceID: String?,
        finishedAt: Date,
        transcript: String,
        output: String
    ) -> UUID {
        let key: String
        if let sourceID, sourceID.isEmpty == false {
            key = "\(app.rawValue)|id|\(sourceID)"
        } else {
            key = "\(app.rawValue)|content|\(Int64(finishedAt.timeIntervalSince1970))|\(transcript)|\(output)"
        }
        let digest = Array(SHA256.hash(data: Data(key.utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    // MARK: - Helpers

    static func readBoundedJSON(from url: URL, maximumBytes: Int) -> Any? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              (values.fileSize ?? 0) <= maximumBytes
        else {
            return nil
        }
        guard let data = try? Data(contentsOf: url), data.count <= maximumBytes else {
            return nil
        }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func firstColumn(in columnsByLower: [String: String], matching candidates: [String]) -> String? {
        for candidate in candidates {
            if let exact = columnsByLower[candidate] {
                return exact
            }
        }
        return nil
    }

    private static func lowercasedKeys(_ dict: [String: Any]) -> [String: Any] {
        Dictionary(dict.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    private static func firstString(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty == false {
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func firstDate(in dict: [String: Any], keys: [String]) -> Date? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let str = raw as? String, let parsed = parseDate(str) {
                return parsed
            }
            if let num = raw as? Double, let parsed = dateFromEpoch(num) {
                return parsed
            }
            if let num = raw as? Int, let parsed = dateFromEpoch(Double(num)) {
                return parsed
            }
        }
        return nil
    }

    private static func firstDuration(in dict: [String: Any], keys: [String]) -> TimeInterval? {
        for key in keys {
            if let num = dict[key] as? Double, num > 0 {
                // Superwhisper stores duration in milliseconds in some versions (> 10_000 for short clips? keep seconds unless clearly ms? Leave seconds if <= 36000).
                return num > 86_400 ? num / 1_000.0 : num
            }
            if let num = dict[key] as? Int, num > 0 {
                let value = Double(num)
                return value > 86_400 ? value / 1_000.0 : value
            }
        }
        return nil
    }

    private static func splitAliasList(_ value: String) -> [String] {
        value.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isEmpty == false }
    }

    /// "2025-07-10 12:34:56.789 +00:00" and its common variants: slashes in the date, "T" for the space,
    /// no fraction, no seconds, no time at all, and a zone that is "Z", attached, written without a
    /// colon, or missing.
    private static let timestamp = try! NSRegularExpression(
        pattern: #"^([0-9]{4})[-/]([0-9]{1,2})[-/]([0-9]{1,2})(?:[Tt ]([0-9]{1,2}):([0-9]{1,2})(?::([0-9]{1,2})(?:[.,]([0-9]+))?)? ?(?:[Zz]|UTC|GMT|([+-])([0-9]{2})(?::?([0-9]{2}))?)?)?$"#
    )

    /// 2000 to 2100. No dictation is older, so an earlier value is a duration or an empty field.
    private static let plausibleSeconds = 946_684_800.0...4_102_444_800.0

    /// Reads a date as text or as a number since 1970. A date without a time zone is taken as UTC.
    static func parseDate(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = Double(text) { return dateFromEpoch(number) }
        guard let match = timestamp.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        func part(_ group: Int) -> String? {
            Range(match.range(at: group), in: text).map { String(text[$0]) }
        }
        func number(_ group: Int) -> Int {
            part(group).flatMap(Int.init) ?? 0
        }
        let components = DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: .gmt,
            year: number(1), month: number(2), day: number(3),
            hour: number(4), minute: number(5), second: number(6)
        )
        guard components.isValidDate, let date = components.date else { return nil }
        let fraction = part(7).flatMap { Double("0." + $0) } ?? 0
        let offset = Double(number(9) * 3_600 + number(10) * 60) * (part(8) == "-" ? -1 : 1)
        let seconds = date.timeIntervalSince1970 + fraction - offset
        return plausibleSeconds.contains(seconds) ? Date(timeIntervalSince1970: seconds) : nil
    }

    /// Reads seconds, milliseconds, microseconds, or nanoseconds since 1970: only one can be plausible.
    private static func dateFromEpoch(_ value: Double) -> Date? {
        [1, 1e3, 1e6, 1e9].lazy
            .map { value / $0 }
            .first(where: plausibleSeconds.contains)
            .map(Date.init(timeIntervalSince1970:))
    }
}
