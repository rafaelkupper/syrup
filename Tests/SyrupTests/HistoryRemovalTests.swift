import Foundation
import Testing
@testable import Syrup

@MainActor
struct HistoryRemovalTests {
    @Test
    func removeDeletesPersistedRecordSkipsWriteForMemoryOnlyAndIgnoresUnknownID() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: testDomainName("SyrupHistoryRemoval"), directoryHint: .isDirectory)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = HistoryStore(persistenceEnabled: true, storageDirectory: directory)
        var removedBatches: [Set<UUID>] = []
        store.onRecordsRemoved = { removedBatches.append($0) }

        let kept = makeRecord("kept")
        let deleted = makeRecord("deleted")
        let volatile = makeRecord("volatile")
        store.append(kept)
        store.append(deleted)
        store.append(volatile, forceMemoryOnly: true)
        await store.flush()

        // Removing a persisted record updates memory, disk, and invokes callback.
        store.remove(id: deleted.id)
        await store.flush()
        #expect(store.records.map(\.transcript) == ["volatile", "kept"])
        #expect(removedBatches == [[deleted.id]])
        let reloaded = HistoryStore(persistenceEnabled: true, storageDirectory: directory)
        #expect(reloaded.records.map(\.transcript) == ["kept"])

        // Lock directory: removing a memory-only record or unknown ID must not attempt a disk write.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        store.remove(id: UUID())
        #expect(removedBatches == [[deleted.id]])

        store.remove(id: volatile.id)
        await store.flush()
        #expect(store.records.map(\.transcript) == ["kept"])
        #expect(store.isMemoryOnly(id: volatile.id) == false)
        #expect(removedBatches == [[deleted.id], [volatile.id]])
        #expect(store.persistenceError == nil)

        // Removing the only remaining record works cleanly too.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        store.remove(id: kept.id)
        await store.flush()
        #expect(store.records.isEmpty)
        #expect(removedBatches == [[deleted.id], [volatile.id], [kept.id]])
    }

    @Test
    func clearNotifiesRemovedIDsOnlyWhenNonEmpty() async {
        let store = HistoryStore()
        var removedBatches: [Set<UUID>] = []
        store.onRecordsRemoved = { removedBatches.append($0) }

        #expect(await store.clear())
        #expect(removedBatches.isEmpty)

        let first = makeRecord("one")
        let second = makeRecord("two")
        store.append(first)
        store.append(second)
        #expect(await store.clear())
        #expect(removedBatches == [Set([first.id, second.id])])
    }

    @Test
    func removingRecordCancelsInFlightPasteLastWhileEmptyRemovalDoesNot() async throws {
        let settings = makeTestSettings()
        settings.autoPasteEnabled = true
        settings.pinDeliveryTarget = true

        // Keep two records so deleting the newest still leaves canCopyLastResult == true;
        // only onRecordsRemoved -> handleRecordsRemoved prevents pasting the deleted text.
        let older = makeRecord("older")
        let newer = makeRecord("newer")
        let history = HistoryStore()
        history.append(older)
        history.append(newer)
        let pasteboard = SpyPasteboard()
        let paster = SpyAutoPaster()
        var gate: CheckedContinuation<DeliveryTarget?, Never>?
        defer { gate?.resume(returning: nil) }

        let state = makeState(
            settings: settings,
            pasteboard: pasteboard,
            history: history,
            autoPaster: paster,
            captureDeliveryTarget: { _ in
                await withCheckedContinuation { gate = $0 }
            }
        )

        // Removing the newest record while Paste Last is waiting cancels delivery.
        let cancelledTask = Task { await state.pasteLastResult() }
        try #require(await eventually(timeout: .seconds(1)) { gate != nil })
        history.remove(id: newer.id)
        #expect(state.canCopyLastResult)
        gate?.resume(returning: DeliveryTarget(checkCurrent: { true }))
        gate = nil
        await cancelledTask.value
        #expect(pasteboard.writes.isEmpty)
        #expect(paster.pasteCount == 0)

        // An empty removal set must NOT cancel an in-flight Paste Last.
        let completedTask = Task { await state.pasteLastResult() }
        try #require(await eventually(timeout: .seconds(1)) { gate != nil })
        state.results.handleRecordsRemoved([])
        gate?.resume(returning: DeliveryTarget(checkCurrent: { true }))
        gate = nil
        await completedTask.value
        #expect(pasteboard.writes == ["out older"])
        #expect(paster.pasteCount == 1)
    }

    private func makeRecord(_ transcript: String) -> DictationRecord {
        DictationRecord(
            id: UUID(),
            finishedAt: .now,
            transcript: transcript,
            output: "out \(transcript)",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success,
            provider: .openAICompatible
        )
    }
}
