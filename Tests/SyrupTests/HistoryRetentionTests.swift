import Foundation
import Testing
@testable import Syrup

@MainActor
struct HistoryRetentionTests {
    @Test
    func limitsNormalizeKnownChoicesAndExpireAtExactBoundary() {
        for choice in HistoryLimits.capacityChoices {
            #expect(HistoryLimits.normalizedCapacity(choice) == choice)
        }
        #expect(HistoryLimits.normalizedCapacity(0) == HistoryLimits.defaultPersistedCapacity)
        #expect(HistoryLimits.normalizedCapacity(-5) == HistoryLimits.defaultPersistedCapacity)
        #expect(HistoryLimits.normalizedCapacity(42) == HistoryLimits.defaultPersistedCapacity)

        for choice in HistoryLimits.retentionDayChoices {
            #expect(HistoryLimits.normalizedRetentionDays(choice) == choice)
        }
        #expect(HistoryLimits.normalizedRetentionDays(-1) == 0)
        #expect(HistoryLimits.normalizedRetentionDays(14) == 0)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let exactSevenDaysOld = makeRecord(transcript: "exact", finishedAt: now.addingTimeInterval(-7 * 86_400))
        let oneSecondYounger = makeRecord(transcript: "fresh", finishedAt: now.addingTimeInterval(-7 * 86_400 + 1))
        let ancient = makeRecord(transcript: "ancient", finishedAt: now.addingTimeInterval(-400 * 86_400))

        let forever = HistoryLimits(capacity: 2, retentionDays: 0)
        #expect(forever.isExpired(exactSevenDaysOld, now: now) == false)
        #expect(forever.isExpired(ancient, now: now) == false)
        #expect(forever.kept([oneSecondYounger, exactSevenDaysOld, ancient], now: now).map(\.transcript) == ["fresh", "exact"])

        let sevenDays = HistoryLimits(capacity: 2, retentionDays: 7)
        #expect(sevenDays.isExpired(exactSevenDaysOld, now: now))
        #expect(sevenDays.isExpired(oneSecondYounger, now: now) == false)
        #expect(sevenDays.kept([exactSevenDaysOld, oneSecondYounger, ancient], now: now).map(\.transcript) == ["fresh"])

        let zeroCapacity = HistoryLimits(capacity: 0, retentionDays: 0)
        #expect(zeroCapacity.kept([oneSecondYounger, exactSevenDaysOld], now: now).map(\.transcript) == ["fresh"])
    }

    @Test
    func loadFiltersWithoutWritingInInitAndPruneRewritesStaleFileOnce() async throws {
        let directory = temporaryDirectory("SyrupStalePrune")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "history.json")
        let baseNow = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = makeRecord(transcript: "fresh", finishedAt: baseNow.addingTimeInterval(-3_600))
        let expired = makeRecord(transcript: "expired", finishedAt: baseNow.addingTimeInterval(-8 * 86_400))
        try JSONEncoder().encode([fresh, expired]).write(to: file)

        var clock = baseNow
        let store = HistoryStore(
            capacity: 50,
            retentionDays: 7,
            persistenceEnabled: true,
            storageDirectory: directory,
            now: { clock }
        )
        #expect(store.currentDate() == baseNow)
        #expect(store.records.map(\.transcript) == ["fresh"])
        // Init must not write to disk.
        let diskBeforePrune = try JSONDecoder().decode([DictationRecord].self, from: Data(contentsOf: file))
        #expect(diskBeforePrune.count == 2)

        var removedBatches: [Set<UUID>] = []
        store.onRecordsRemoved = { removedBatches.append($0) }

        // First prune rewrites stale file, with no new in-memory removals.
        store.prune()
        await store.flush()
        #expect(removedBatches.isEmpty)
        let diskAfterPrune = try JSONDecoder().decode([DictationRecord].self, from: Data(contentsOf: file))
        #expect(diskAfterPrune.map(\.transcript) == ["fresh"])

        // Second prune must not attempt a disk write because fileIsStale was cleared.
        let sentinel = Data("sentinel-not-rewritten".utf8)
        try sentinel.write(to: file)
        store.prune()
        await store.flush()
        #expect(store.persistenceError == nil)
        #expect(try Data(contentsOf: file) == sentinel)
        try JSONEncoder().encode([fresh]).write(to: file)

        // Fresh load with no dropped records also marks fileIsStale false and does not write on prune.
        let cleanStore = HistoryStore(
            capacity: 50,
            retentionDays: 7,
            persistenceEnabled: true,
            storageDirectory: directory,
            now: { clock }
        )
        cleanStore.prune()
        await cleanStore.flush()
        #expect(cleanStore.persistenceError == nil)

        // Fresh store with no history.json on disk must start non-stale and not write on prune.
        let emptyLockedDirectory = temporaryDirectory("SyrupEmptyNonStale")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: emptyLockedDirectory.path)
            try? FileManager.default.removeItem(at: emptyLockedDirectory)
        }
        try FileManager.default.createDirectory(at: emptyLockedDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: emptyLockedDirectory.path)
        let emptyStore = HistoryStore(
            capacity: 50,
            retentionDays: 7,
            persistenceEnabled: true,
            storageDirectory: emptyLockedDirectory,
            now: { clock }
        )
        emptyStore.prune()
        await emptyStore.flush()
        #expect(emptyStore.persistenceError == nil)
        #expect(FileManager.default.fileExists(atPath: emptyLockedDirectory.appending(path: "history.json").path) == false)

        // Advance clock past retention: prune removes fresh record, notifies listener, and rewrites file.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        clock = baseNow.addingTimeInterval(7 * 86_400)
        store.prune()
        await store.flush()
        #expect(store.records.isEmpty)
        #expect(removedBatches == [[fresh.id]])
        let diskAfterExpiry = try JSONDecoder().decode([DictationRecord].self, from: Data(contentsOf: file))
        #expect(diskAfterExpiry.isEmpty)
    }

    @Test
    func forceMemoryOnlyStaysOffDiskAndEvictionCleansVolatilityAndNotifies() async throws {
        let directory = temporaryDirectory("SyrupForceMemoryOnly")
        defer { try? FileManager.default.removeItem(at: directory) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let store = HistoryStore(
            capacity: 2,
            retentionDays: 7,
            persistenceEnabled: true,
            storageDirectory: directory,
            now: { clock }
        )
        var removedBatches: [Set<UUID>] = []
        store.onRecordsRemoved = { removedBatches.append($0) }

        let volatileRecord = makeRecord(transcript: "volatile", finishedAt: clock)
        let persistedRecord = makeRecord(transcript: "persisted", finishedAt: clock.addingTimeInterval(10))
        store.append(volatileRecord, forceMemoryOnly: true)
        store.append(persistedRecord, forceMemoryOnly: false)
        await store.flush()

        #expect(removedBatches.isEmpty)
        #expect(store.isMemoryOnly(id: volatileRecord.id))
        #expect(store.isMemoryOnly(id: persistedRecord.id) == false)

        let reloaded = HistoryStore(persistenceEnabled: true, storageDirectory: directory, now: { clock })
        #expect(reloaded.records.map(\.transcript) == ["persisted"])

        // Capacity eviction notifies and drops volatile ID from memoryOnlyIDs.
        let newest = makeRecord(transcript: "newest", finishedAt: clock.addingTimeInterval(20))
        store.append(newest)
        #expect(removedBatches == [[volatileRecord.id]])
        #expect(store.isMemoryOnly(id: volatileRecord.id) == false)

        // Age pruning also drops volatile IDs from memoryOnlyIDs.
        let oldVolatile = makeRecord(transcript: "oldVolatile", finishedAt: clock.addingTimeInterval(-6 * 86_400))
        store.append(oldVolatile, forceMemoryOnly: true)
        #expect(store.isMemoryOnly(id: oldVolatile.id))
        clock = clock.addingTimeInterval(2 * 86_400)
        store.prune()
        #expect(store.isMemoryOnly(id: oldVolatile.id) == false)
    }

    @Test
    func settingsNormalizeHistoryLimitsRejectCFBooleanAndSyncPrivacyOptIns() async throws {
        let suite = testDomainName("SyrupHistoryLimitsSettings")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // CFBoolean in UserDefaults must not coerce to 1 day or 1 capacity.
        defaults.set(true, forKey: "historyRetentionDays")
        defaults.set(true, forKey: "historyCapacity")
        let fromBool = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(fromBool.historyRetentionDays == 0)
        #expect(fromBool.historyCapacity == HistoryLimits.defaultPersistedCapacity)
        #expect(fromBool.historyLimits == HistoryLimits(capacity: HistoryStore.defaultCapacity, retentionDays: 0))

        // Invalid string or out-of-range ints normalize to defaults.
        defaults.set("30", forKey: "historyRetentionDays")
        defaults.set(999, forKey: "historyCapacity")
        let fromInvalid = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(fromInvalid.historyRetentionDays == 0)
        #expect(fromInvalid.historyCapacity == HistoryLimits.defaultPersistedCapacity)

        // Valid stored integers load cleanly.
        defaults.set(30, forKey: "historyRetentionDays")
        defaults.set(200, forKey: "historyCapacity")
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(settings.historyRetentionDays == 30)
        #expect(settings.historyCapacity == 200)
        #expect(settings.historyLimits == HistoryLimits(capacity: HistoryStore.defaultCapacity, retentionDays: 0))

        let directory = temporaryDirectory("SyrupOptInLimits")
        defer { try? FileManager.default.removeItem(at: directory) }
        let baseNow = Date(timeIntervalSince1970: 1_800_000_000)
        let history = HistoryStore(
            capacity: 4,
            retentionDays: 0,
            persistenceEnabled: false,
            storageDirectory: directory,
            now: { baseNow }
        )
        // attach(history:) must not overwrite explicit test capacity.
        settings.privacyOptIns.attach(history: history)
        for index in 0..<6 {
            history.append(makeRecord(transcript: "\(index)", finishedAt: baseNow.addingTimeInterval(Double(-index))))
        }
        #expect(history.records.count == 4)

        // Updating capacity/retention while persistHistory is off persists preferences without changing live in-memory limits.
        settings.privacyOptIns.setHistoryCapacity(50)
        settings.privacyOptIns.setHistoryRetentionDays(7)
        #expect(settings.historyCapacity == 50)
        #expect(settings.historyRetentionDays == 7)
        #expect(defaults.integer(forKey: "historyCapacity") == 50)
        #expect(defaults.integer(forKey: "historyRetentionDays") == 7)
        history.append(makeRecord(transcript: "oldWhileOff", finishedAt: baseNow.addingTimeInterval(-10 * 86_400)))
        #expect(history.records.count == 4)
        #expect(history.records.first?.transcript == "oldWhileOff")

        // Turning persistence on pushes persisted limits (capacity 50, retention 7 -> expires oldWhileOff, allows >20).
        await settings.privacyOptIns.setPersistHistory(true)
        #expect(settings.persistHistory)
        #expect(settings.historyLimits == HistoryLimits(capacity: 50, retentionDays: 7))
        #expect(history.records.contains { $0.transcript == "oldWhileOff" } == false)

        for index in 0..<25 {
            history.append(makeRecord(transcript: "p\(index)", finishedAt: baseNow.addingTimeInterval(Double(-index * 3_600))))
        }
        #expect(history.records.count == 28)

        // Tightening capacity while persisted trims immediately.
        settings.privacyOptIns.setHistoryCapacity(20)
        #expect(history.records.count == 20)

        // Tightening retention while persisted prunes immediately (p24 is exactly 24h old).
        settings.privacyOptIns.setHistoryRetentionDays(1)
        #expect(history.records.count == 19)
        #expect(history.records.allSatisfy { baseNow.timeIntervalSince($0.finishedAt) < 86_400 })

        // Raising capacity again then disabling persistence restores default in-memory capacity (20).
        settings.privacyOptIns.setHistoryCapacity(50)
        settings.privacyOptIns.setHistoryRetentionDays(0)
        for index in 0..<30 {
            history.append(makeRecord(transcript: "m\(index)", finishedAt: baseNow))
        }
        #expect(history.records.count == 49)
        await settings.privacyOptIns.setPersistHistory(false)
        #expect(settings.persistHistory == false)
        #expect(history.records.count == HistoryStore.defaultCapacity)
    }

    private func makeRecord(transcript: String, finishedAt: Date) -> DictationRecord {
        DictationRecord(
            id: UUID(),
            finishedAt: finishedAt,
            transcript: transcript,
            output: "out \(transcript)",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success,
            provider: .openAICompatible
        )
    }

    private func temporaryDirectory(_ prefix: String) -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: testDomainName(prefix), directoryHint: .isDirectory)
    }
}
