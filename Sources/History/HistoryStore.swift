import CryptoKit
import Foundation
import Observation
import OSLog

/// What an import did. Every offered entry was added, skipped, or trimmed; all zero means History was
/// being changed and took nothing.
struct HistoryImportResult: Equatable, Sendable {
    var added = 0
    var skippedDuplicates = 0
    /// Offered entries left out because they are past the age limit or found no room.
    var trimmedByLimits = 0
    /// Results already in History that were removed to make room.
    var displacedExisting = 0
}

/// What importing would do, worked out without changing anything.
struct HistoryImportPreview: Equatable, Sendable {
    /// Results already in History that would have to go to make room for every newer entry.
    var wouldDisplaceExisting = 0
    /// Entries that would be added if those results went.
    var wouldAdd = 0
    /// Entries that fit without removing anything.
    var wouldFitWithoutDisplacing = 0
}

@MainActor
protocol HistoryRecording: AnyObject {
    var records: [DictationRecord] { get }
    func append(_ record: DictationRecord)
    func clear() async -> Bool
}

@MainActor
@Observable
final class HistoryStore: HistoryRecording {
    static let defaultCapacity = 20

    private(set) var records: [DictationRecord] = []
    private(set) var persistenceError: String?
    /// A history file from an earlier launch is still on disk although Keep history is off, because
    /// deleting it failed. Settings shows it and offers to try again.
    private(set) var leftoverFileRemains = false
    private(set) var isChangingPersistence = false
    /// Results in the history file that this build cannot read, for example from a newer one. They are
    /// written back with every save, so a build that can read them still finds them.
    private var unreadableRows: [UnreadableHistoryRow] = []
    /// When the history file that could not be read, now set aside next to the current one, was saved.
    private var unreadableFileDate: Date?
    /// The unreadable file could not be set aside, so nothing is saved over it.
    private var isSavingBlocked = false

    /// Saved history that this build cannot show is still on this Mac. Clearing History deletes it.
    var holdsUnreadableHistory: Bool {
        unreadableRows.isEmpty == false || unreadableFileDate != nil || isSavingBlocked
    }

    @ObservationIgnored private var limits: HistoryLimits
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var fileIsStale = false
    @ObservationIgnored var onRecordsRemoved: (@MainActor (Set<UUID>) -> Void)?
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let fileManager: FileManager
    @ObservationIgnored private let logger = Logger(subsystem: "org.syrup.SyrupApp", category: "History")
    @ObservationIgnored private var isPersistenceEnabled: Bool
    @ObservationIgnored private let disk: HistoryDisk
    @ObservationIgnored private var pendingWrite: Task<Void, Never>?
    /// Records made while persistence was off. They stay in memory for this session and are never
    /// written, even after persistence is turned on: keeping history applies from that moment on.
    @ObservationIgnored private var memoryOnlyIDs: Set<UUID> = []

    init(
        capacity: Int = HistoryStore.defaultCapacity,
        retentionDays: Int = 0,
        persistenceEnabled: Bool = false,
        storageDirectory: URL? = nil,
        fileManager: FileManager = .default,
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.limits = HistoryLimits(capacity: capacity, retentionDays: retentionDays)
        self.now = now
        self.fileManager = fileManager
        self.isPersistenceEnabled = persistenceEnabled
        let baseDirectory = storageDirectory ?? Self.defaultStorageDirectory(fileManager: fileManager)
        self.fileURL = baseDirectory.appending(path: "history.json")
        self.disk = HistoryDisk(fileURL: self.fileURL)

        if persistenceEnabled {
            loadFromDisk()
        }
    }

    func isMemoryOnly(id: UUID) -> Bool {
        memoryOnlyIDs.contains(id)
    }

    func currentDate() -> Date {
        now()
    }

    func append(_ record: DictationRecord) {
        append(record, forceMemoryOnly: false)
    }

    func append(_ record: DictationRecord, forceMemoryOnly: Bool) {
        if isPersistenceEnabled == false || forceMemoryOnly {
            memoryOnlyIDs.insert(record.id)
        }
        let previousIDs = Set(records.map(\.id))
        let next = limits.kept([record] + records, now: now())
        records = next
        memoryOnlyIDs.formIntersection(next.map(\.id))
        let removedIDs = previousIDs.subtracting(next.map(\.id))
        if removedIDs.isEmpty == false {
            onRecordsRemoved?(removedIDs)
        }
        saveIfNeeded()
    }

    /// How an import would change History, so Settings can ask before anything is removed.
    func previewImport(_ incoming: [DictationRecord]) -> HistoryImportPreview {
        let replacing = merging(incoming, displacingAtMost: .max).result
        return HistoryImportPreview(
            wouldDisplaceExisting: replacing.displacedExisting,
            wouldAdd: replacing.added,
            wouldFitWithoutDisplacing: merging(incoming, displacingAtMost: 0).result.added
        )
    }

    /// Merges imported text-only records newest-first while deduplicating against existing rows
    /// and honoring Syrup's persistence opt-in, capacity, and retention window. Results already in
    /// History stay, except for up to `allowance` of the oldest, the number the user agreed to remove.
    @discardableResult
    func importRecords(_ incoming: [DictationRecord], displacingAtMost allowance: Int = 0) -> HistoryImportResult {
        guard isChangingPersistence == false else { return HistoryImportResult() }
        let merged = merging(incoming, displacingAtMost: allowance)
        guard merged.result.added > 0 else { return merged.result }

        let previousIDs = Set(records.map(\.id))
        let keptIDs = Set(merged.records.map(\.id))
        if isPersistenceEnabled == false {
            memoryOnlyIDs.formUnion(keptIDs.subtracting(previousIDs))
        }
        records = merged.records
        memoryOnlyIDs.formIntersection(keptIDs)
        let removedIDs = previousIDs.subtracting(keptIDs)
        if removedIDs.isEmpty == false {
            onRecordsRemoved?(removedIDs)
        }
        saveIfNeeded()
        return merged.result
    }

    private func merging(
        _ incoming: [DictationRecord],
        displacingAtMost allowance: Int
    ) -> (records: [DictationRecord], result: HistoryImportResult) {
        var seenIDs = Set(records.map(\.id))
        var seenSignatures = Set(records.map(Self.dedupSignature))
        var new: [DictationRecord] = []
        for record in incoming {
            let signature = Self.dedupSignature(record)
            if seenIDs.contains(record.id) || seenSignatures.contains(signature) { continue }
            seenIDs.insert(record.id)
            seenSignatures.insert(signature)
            new.append(record)
        }

        let date = now()
        let existing = records.filter { limits.isExpired($0, now: date) == false }.sorted(by: Self.isNewer)
        let entries = new.filter { limits.isExpired($0, now: date) == false }.sorted(by: Self.isNewer)
        let capacity = max(1, limits.capacity)
        let entryIDs = Set(entries.map(\.id))
        let newest = (existing + entries).sorted(by: Self.isNewer).prefix(capacity)
        let pushedOut = existing.count - newest.count(where: { entryIDs.contains($0.id) == false })
        let displaced = min(pushedOut, allowance)
        let keptExisting = existing.dropLast(displaced)
        let added = entries.prefix(max(0, capacity - keptExisting.count))
        return (
            (keptExisting + added).sorted(by: Self.isNewer),
            HistoryImportResult(
                added: added.count,
                skippedDuplicates: incoming.count - new.count,
                trimmedByLimits: new.count - added.count,
                displacedExisting: displaced
            )
        )
    }

    private static func isNewer(_ lhs: DictationRecord, _ rhs: DictationRecord) -> Bool {
        if lhs.finishedAt != rhs.finishedAt {
            return lhs.finishedAt > rhs.finishedAt
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private static func dedupSignature(_ record: DictationRecord) -> String {
        "\(Int64(record.finishedAt.timeIntervalSince1970))|\(record.transcript)|\(record.output ?? "")"
    }

    func setLimits(_ limits: HistoryLimits) {
        self.limits = limits
        prune()
    }

    func prune() {
        deleteUnreadableFileIfExpired()
        let kept = limits.kept(records, now: now())
        guard kept.count != records.count
                || keptUnreadableRows(beside: kept).count != unreadableRows.count
                || fileIsStale
        else { return }
        let removedIDs = Set(records.map(\.id)).subtracting(kept.map(\.id))
        records = kept
        memoryOnlyIDs.formIntersection(kept.map(\.id))
        fileIsStale = false
        if removedIDs.isEmpty == false {
            onRecordsRemoved?(removedIDs)
        }
        saveIfNeeded()
    }

    func remove(id: UUID) {
        guard isChangingPersistence == false else { return }
        guard records.contains(where: { $0.id == id }) else { return }
        let wasMemoryOnly = memoryOnlyIDs.contains(id)
        records.removeAll { $0.id == id }
        memoryOnlyIDs.remove(id)
        onRecordsRemoved?([id])
        if wasMemoryOnly == false {
            saveIfNeeded()
        }
    }

    @discardableResult
    func clear() async -> Bool {
        guard isChangingPersistence == false else { return false }
        let removedIDs = Set(records.map(\.id))
        isChangingPersistence = true
        await flush()
        do {
            try await disk.delete()
            forgetUnreadableHistory()
            records.removeAll { removedIDs.contains($0.id) }
            memoryOnlyIDs.subtract(removedIDs)
            if removedIDs.isEmpty == false {
                onRecordsRemoved?(removedIDs)
            }
            persistenceError = nil
            isChangingPersistence = false
            if records.isEmpty == false { saveIfNeeded() }
            return true
        } catch {
            persistenceError = "History could not be deleted. Existing history was kept."
            isChangingPersistence = false
            saveIfNeeded()
            return false
        }
    }

    /// At launch with Keep history off, deletes a history file left on disk, for example after the
    /// preferences were reset while the file stayed. Only the app calls it, at launch: a test's store
    /// may point at the real folder.
    func deleteLeftoverFileIfPersistenceIsOff() async {
        guard isPersistenceEnabled == false else { return }
        do {
            try await disk.delete()
            if leftoverFileRemains {
                leftoverFileRemains = false
                persistenceError = nil
            }
        } catch {
            logger.error("history_leftover_delete_failed code=\((error as NSError).code, privacy: .public)")
            leftoverFileRemains = true
            persistenceError = "History from an earlier session could not be deleted from this Mac."
        }
    }

    @discardableResult
    func setPersistenceEnabled(_ isEnabled: Bool) async -> Bool {
        guard isChangingPersistence == false else { return false }
        guard isEnabled != isPersistenceEnabled else { return true }
        if isEnabled {
            isPersistenceEnabled = true
            saveIfNeeded()
            return true
        }
        isChangingPersistence = true
        await flush()
        do {
            try await disk.delete()
            forgetUnreadableHistory()
            isPersistenceEnabled = false
            memoryOnlyIDs = Set(records.map(\.id))
            persistenceError = nil
            isChangingPersistence = false
            return true
        } catch {
            persistenceError = "History could not be deleted. Keep history remains enabled."
            isChangingPersistence = false
            saveIfNeeded()
            return false
        }
    }

    func flush() async { await pendingWrite?.value }

    private func loadFromDisk() {
        unreadableFileDate = unreadableFiles().map(savedDate).max()
        guard fileManager.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return }

        do {
            let data = try Data(contentsOf: fileURL)
            let rows = try JSONDecoder().decode([LossyDictationRecord].self, from: data)
            let decodedRecords = rows.compactMap(\.record)
            records = limits.kept(decodedRecords, now: now())
            unreadableRows = UnreadableHistoryRow.rows(in: data, decodedAs: rows)
            let keptRows = keptUnreadableRows(beside: records)
            fileIsStale = records.count != decodedRecords.count || keptRows.count != unreadableRows.count
            unreadableRows = keptRows
            if rows.count != decodedRecords.count {
                logger.error("history_rows_unreadable count=\(rows.count - decodedRecords.count, privacy: .public)")
            }
        } catch {
            logger.error("history_load_failed code=\((error as NSError).code, privacy: .public)")
            records = []
            setUnreadableFileAside()
        }
    }

    /// Moves a history file this build cannot read to `history.unreadable.<digest>.json`, so the next
    /// save does not replace it. Only the newest such file is kept.
    private func setUnreadableFileAside() {
        let older = unreadableFiles()
        let digest = (try? Data(contentsOf: fileURL)).map { data in
            SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        let backup = fileURL.deletingLastPathComponent()
            .appending(path: "\(HistoryDisk.unreadablePrefix)\(digest ?? "unknown").json")
        let backupPath = backup.path(percentEncoded: false)
        guard rename(fileURL.path(percentEncoded: false), backupPath) == 0 else {
            logger.error("history_set_aside_failed code=\(errno, privacy: .public)")
            isSavingBlocked = true
            persistenceError = "Saved history could not be read or moved, so new results are not saved. Clear History deletes it."
            return
        }
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupPath)
        for file in older where file.lastPathComponent != backup.lastPathComponent {
            try? fileManager.removeItem(at: file)
        }
        unreadableFileDate = savedDate(of: backup)
        persistenceError = "Saved history could not be read, so History started empty. The old file was set aside on this Mac. Clear History deletes it."
    }

    private func unreadableFiles() -> [URL] {
        (try? HistoryDisk.unreadableFiles(beside: fileURL, fileManager: fileManager)) ?? []
    }

    private func savedDate(of file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now()
    }

    /// Everything in a file that was last saved before the age limit began is past that limit.
    private func deleteUnreadableFileIfExpired() {
        guard let savedAt = unreadableFileDate, isExpired(savedAt), isChangingPersistence == false else { return }
        unreadableFileDate = nil
        let previous = pendingWrite
        pendingWrite = Task { [weak self, disk, logger] in
            await previous?.value
            do {
                try await disk.deleteUnreadableFiles()
            } catch {
                logger.error("history_unreadable_delete_failed code=\((error as NSError).code, privacy: .public)")
                self?.unreadableFileDate = savedAt
            }
        }
    }

    /// The rows this build cannot read that the limits would still keep if it could.
    private func keptUnreadableRows(beside records: [DictationRecord]) -> [UnreadableHistoryRow] {
        guard unreadableRows.isEmpty == false else { return [] }
        let isFull = records.count >= max(1, limits.capacity)
        let oldest = isFull ? records.map(\.finishedAt).min() : nil
        return unreadableRows.filter { row in
            isExpired(row.finishedAt) == false && oldest.map { row.finishedAt > $0 } ?? true
        }
    }

    private func isExpired(_ date: Date) -> Bool {
        limits.retentionDays > 0 && now().timeIntervalSince(date) >= Double(limits.retentionDays) * 86_400
    }

    private func forgetUnreadableHistory() {
        unreadableRows = []
        unreadableFileDate = nil
        isSavingBlocked = false
    }

    private func saveIfNeeded() {
        guard isPersistenceEnabled, isChangingPersistence == false, isSavingBlocked == false else { return }
        let snapshot = records.filter { memoryOnlyIDs.contains($0.id) == false }
        unreadableRows = keptUnreadableRows(beside: records)
        let previous = pendingWrite
        pendingWrite = Task { [weak self, disk, unreadableRows] in
            await previous?.value
            do {
                try await disk.save(snapshot, keeping: unreadableRows)
            } catch {
                self?.persistenceError = "History could not be saved. Recent results remain available in memory."
            }
        }
    }

    private static func defaultStorageDirectory(fileManager: FileManager) -> URL {
        let baseURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory

        return baseURL
            .appending(path: "Syrup", directoryHint: .isDirectory)
            .appending(path: "History", directoryHint: .isDirectory)
    }
}

/// One row of the history file that this build cannot decode, kept as it was written.
private struct UnreadableHistoryRow: Sendable {
    let json: Data
    let finishedAt: Date

    /// The rows of `data` that did not decode, newest first. A row without a readable date counts as
    /// the oldest there is.
    static func rows(in data: Data, decodedAs decoded: [LossyDictationRecord]) -> [UnreadableHistoryRow] {
        guard decoded.contains(where: { $0.record == nil }),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [Any],
              raw.count == decoded.count
        else { return [] }
        return zip(raw, decoded).compactMap { raw, decoded -> UnreadableHistoryRow? in
            guard decoded.record == nil, let row = raw as? [String: Any],
                  let json = try? JSONSerialization.data(withJSONObject: row)
            else { return nil }
            let seconds = row["finishedAt"] as? Double
            return UnreadableHistoryRow(
                json: json,
                finishedAt: seconds.map(Date.init(timeIntervalSinceReferenceDate:)) ?? .distantPast
            )
        }
        .sorted { $0.finishedAt > $1.finishedAt }
    }
}

private actor HistoryDisk {
    static let unreadablePrefix = "history.unreadable."

    let fileURL: URL
    let fileManager = FileManager()

    init(fileURL: URL) { self.fileURL = fileURL }

    /// Files from earlier launches that could not be read, set aside next to the history file.
    static func unreadableFiles(beside fileURL: URL, fileManager: FileManager) throws -> [URL] {
        do {
            return try fileManager.contentsOfDirectory(
                at: fileURL.deletingLastPathComponent(),
                includingPropertiesForKeys: [.contentModificationDateKey]
            )
            .filter { $0.lastPathComponent.hasPrefix(unreadablePrefix) }
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    func save(_ records: [DictationRecord], keeping unreadableRows: [UnreadableHistoryRow]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let data = try Self.json(records, keeping: unreadableRows)
        try data.write(to: fileURL, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// Unreadable rows go back between the results by date, so a build that can read them finds the
    /// newest result first.
    private static func json(_ records: [DictationRecord], keeping rows: [UnreadableHistoryRow]) throws -> Data {
        let encoder = JSONEncoder()
        guard rows.isEmpty == false else { return try encoder.encode(records) }
        var remaining = rows[...]
        var elements: [Data] = []
        for record in records {
            while let row = remaining.first, row.finishedAt > record.finishedAt {
                elements.append(row.json)
                remaining.removeFirst()
            }
            elements.append(try encoder.encode(record))
        }
        elements += remaining.map(\.json)
        var data = Data("[".utf8)
        for (index, element) in elements.enumerated() {
            if index > 0 { data.append(UInt8(ascii: ",")) }
            data.append(element)
        }
        data.append(UInt8(ascii: "]"))
        return data
    }

    /// Deletes the history file and any unreadable one set aside next to it.
    func delete() throws {
        try deleteUnreadableFiles()
        try delete(fileURL)
    }

    func deleteUnreadableFiles() throws {
        for file in try Self.unreadableFiles(beside: fileURL, fileManager: fileManager) {
            try delete(file)
        }
    }

    private func delete(_ file: URL) throws {
        do {
            try fileManager.removeItem(at: file)
        } catch CocoaError.fileNoSuchFile {
            // Already absent is the only deletion error that means success.
        }
    }
}
