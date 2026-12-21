import Foundation
import Observation
import OSLog

struct HistoryImportResult: Equatable, Sendable {
    var added = 0
    var skippedDuplicates = 0
    var trimmedByLimits = 0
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

    /// Merges imported text-only records newest-first while deduplicating against existing rows
    /// and honoring Syrup's persistence opt-in, capacity, and retention window.
    @discardableResult
    func importRecords(_ incoming: [DictationRecord]) -> HistoryImportResult {
        guard isChangingPersistence == false else { return HistoryImportResult() }
        var seenIDs = Set(records.map(\.id))
        var seenSignatures = Set(records.map(Self.dedupSignature))
        var newlyAccepted: [DictationRecord] = []
        var skippedDuplicates = 0

        for record in incoming {
            let signature = Self.dedupSignature(record)
            if seenIDs.contains(record.id) || seenSignatures.contains(signature) {
                skippedDuplicates += 1
                continue
            }
            seenIDs.insert(record.id)
            seenSignatures.insert(signature)
            newlyAccepted.append(record)
        }

        guard newlyAccepted.isEmpty == false else {
            return HistoryImportResult(added: 0, skippedDuplicates: skippedDuplicates, trimmedByLimits: 0)
        }

        let newIDs = Set(newlyAccepted.map(\.id))
        if isPersistenceEnabled == false {
            memoryOnlyIDs.formUnion(newIDs)
        }

        let previousIDs = Set(records.map(\.id))
        let combined = (records + newlyAccepted).sorted { lhs, rhs in
            if lhs.finishedAt != rhs.finishedAt {
                return lhs.finishedAt > rhs.finishedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let kept = limits.kept(combined, now: now())
        records = kept
        let keptIDs = Set(kept.map(\.id))
        memoryOnlyIDs.formIntersection(keptIDs)
        let removedPrevious = previousIDs.subtracting(keptIDs)
        if removedPrevious.isEmpty == false {
            onRecordsRemoved?(removedPrevious)
        }
        saveIfNeeded()

        let addedKept = newIDs.intersection(keptIDs).count
        let trimmed = newlyAccepted.count - addedKept
        return HistoryImportResult(
            added: addedKept,
            skippedDuplicates: skippedDuplicates,
            trimmedByLimits: trimmed
        )
    }

    private static func dedupSignature(_ record: DictationRecord) -> String {
        "\(Int64(record.finishedAt.timeIntervalSince1970))|\(record.transcript)|\(record.output ?? "")"
    }

    func setLimits(_ limits: HistoryLimits) {
        self.limits = limits
        prune()
    }

    func prune() {
        let kept = limits.kept(records, now: now())
        guard kept.count != records.count || fileIsStale else { return }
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
        guard fileManager.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return }

        do {
            let data = try Data(contentsOf: fileURL)
            let decodedRecords = try JSONDecoder().decode([LossyDictationRecord].self, from: data).compactMap(\.record)
            records = limits.kept(decodedRecords, now: now())
            fileIsStale = records.count != decodedRecords.count
        } catch {
            logger.error("history_load_failed code=\((error as NSError).code, privacy: .public)")
            records = []
        }
    }

    private func saveIfNeeded() {
        guard isPersistenceEnabled, isChangingPersistence == false else { return }
        let snapshot = records.filter { memoryOnlyIDs.contains($0.id) == false }
        let previous = pendingWrite
        pendingWrite = Task { [weak self, disk] in
            await previous?.value
            do {
                try await disk.save(snapshot)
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

private actor HistoryDisk {
    let fileURL: URL
    let fileManager = FileManager()

    init(fileURL: URL) { self.fileURL = fileURL }

    func save(_ records: [DictationRecord]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let data = try JSONEncoder().encode(records)
        try data.write(to: fileURL, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    func delete() throws {
        do {
            try fileManager.removeItem(at: fileURL)
        } catch CocoaError.fileNoSuchFile {
            // Already absent is the only deletion error that means success.
        }
    }
}
