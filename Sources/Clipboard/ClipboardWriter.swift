import AppKit
import OSLog

enum ClipboardError: Error, Equatable {
    case writeFailed
    /// The write failed and the previous clipboard did not come back: an item with no plain text
    /// (an image or a file), text over the snapshot limit, or a restore the pasteboard refused.
    /// Formatting dropped from an item whose plain text was restored does not count.
    case writeFailedPreviousContentLost
}

@MainActor
protocol PasteboardWriting: AnyObject {
    func write(_ string: String) throws
}

@MainActor
protocol ClipboardPasteboard: AnyObject {
    var pasteboardItems: [NSPasteboardItem]? { get }
    func clearContents() -> Int
    func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) -> Bool
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool
}

extension NSPasteboard: ClipboardPasteboard {}

@MainActor
final class ClipboardWriter: PasteboardWriting {
    static let defaultSnapshotByteLimit = 1_000_000
    nonisolated static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    nonisolated static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private let pasteboard: any ClipboardPasteboard
    private let snapshotByteLimit: Int
    private let makeItem: @MainActor () -> NSPasteboardItem
    private let marksTransient: @MainActor () -> Bool

    init(
        pasteboard: any ClipboardPasteboard = NSPasteboard.general,
        snapshotByteLimit: Int = ClipboardWriter.defaultSnapshotByteLimit,
        makeItem: @escaping @MainActor () -> NSPasteboardItem = { NSPasteboardItem() },
        marksTransient: @escaping @MainActor () -> Bool = { false }
    ) {
        self.pasteboard = pasteboard
        self.snapshotByteLimit = snapshotByteLimit
        self.makeItem = makeItem
        self.marksTransient = marksTransient
    }

    func write(_ string: String) throws {
        let transientItem: NSPasteboardItem?
        if marksTransient() {
            let item = makeItem()
            guard item.setString(string, forType: .string),
                  item.setData(Data(), forType: Self.transientType) else {
                throw ClipboardError.writeFailed
            }
            transientItem = item
        } else {
            transientItem = nil
        }

        let metrics = ClipboardMetricsRecorder()
        let snapshot = metrics.measure(.snapshot) {
            PasteboardSnapshot.capture(from: pasteboard, byteLimit: snapshotByteLimit)
        }
        _ = pasteboard.clearContents()
        let didWrite = metrics.measure(.writeString) {
            if let transientItem {
                pasteboard.writeObjects([transientItem])
            } else {
                pasteboard.setString(string, forType: .string)
            }
        }
        guard didWrite else {
            let restored = metrics.measure(.restore) {
                snapshot.restore(to: pasteboard)
            }
            throw restored && snapshot.lostItem == false
                ? ClipboardError.writeFailed : ClipboardError.writeFailedPreviousContentLost
        }
    }
}

private struct PasteboardSnapshot {
    let items: [PasteboardItemSnapshot]
    let byteCount: Int
    let didSkipData: Bool
    /// Some item will not come back at all, as opposed to coming back as plain text only.
    let lostItem: Bool

    @MainActor
    static func capture(
        from pasteboard: any ClipboardPasteboard,
        byteLimit: Int
    ) -> PasteboardSnapshot {
        let captureLimit = max(0, byteLimit)
        var byteCount = 0
        var didSkipData = false
        var lostItem = false
        var items: [PasteboardItemSnapshot] = []

        for item in pasteboard.pasteboardItems ?? [] {
            let snapshot = PasteboardItemSnapshot(
                item,
                remainingByteLimit: captureLimit - byteCount
            )

            didSkipData = didSkipData || snapshot.didSkipData
            // An item past the remaining limit comes back empty and is lost on its own; the items
            // that fit, before or after it, still come back. So the total never passes the limit.
            guard snapshot.values.isEmpty == false else {
                lostItem = lostItem || item.types.isEmpty == false
                continue
            }
            byteCount += snapshot.byteCount
            items.append(snapshot)
        }

        return PasteboardSnapshot(
            items: items,
            byteCount: byteCount,
            didSkipData: didSkipData,
            lostItem: lostItem
        )
    }

    /// Returns false when the pasteboard refused the restored items.
    @MainActor
    func restore(to pasteboard: any ClipboardPasteboard) -> Bool {
        _ = pasteboard.clearContents()
        let restoredItems = items.map(\.pasteboardItem)
        guard restoredItems.isEmpty == false else { return true }
        return pasteboard.writeObjects(restoredItems)
    }
}

struct PasteboardItemSnapshot {
    let values: [(type: NSPasteboard.PasteboardType, data: Data)]
    let byteCount: Int
    let didSkipData: Bool

    /// Only plain text is captured, along with recognized clipboard-manager markers on items whose
    /// plain text fits. Reading other types can ask the source app to render promised data (an
    /// image, a rich document) on every Syrup write, so they are skipped and reported.
    init(_ item: NSPasteboardItem, remainingByteLimit: Int) {
        var byteCount = 0
        var didSkipData = item.types.contains {
            Self.restorableTypes.contains($0) == false && Self.preservedMarkerTypes.contains($0) == false
        }
        var values: [(type: NSPasteboard.PasteboardType, data: Data)] = []

        // The pasteboard has no size query, so one full read of the text is unavoidable; reading the
        // UTF-8 data directly avoids a second, decoded copy before the limit applies.
        for type in Self.restorableTypes where item.types.contains(type) {
            guard let data = item.data(forType: type) else { continue }
            byteCount += data.count
            if byteCount > remainingByteLimit {
                didSkipData = true
                values = []
                break
            }

            values.append((type: type, data: data))
        }

        if values.isEmpty == false {
            for marker in Self.preservedMarkerTypes where item.types.contains(marker) {
                values.append((type: marker, data: Data()))
            }
        }

        self.values = values
        self.byteCount = byteCount
        self.didSkipData = didSkipData
    }

    private static let restorableTypes: Set<NSPasteboard.PasteboardType> = [.string]
    private static let preservedMarkerTypes: [NSPasteboard.PasteboardType] = [
        ClipboardWriter.transientType,
        ClipboardWriter.concealedType,
    ]

    var pasteboardItem: NSPasteboardItem {
        let item = NSPasteboardItem()
        for value in values {
            _ = item.setData(value.data, forType: value.type)
        }
        return item
    }
}

private enum ClipboardMetricStage: String {
    case snapshot = "pasteboard_snapshot"
    case writeString = "pasteboard_write_string"
    case restore = "pasteboard_restore"
}

private final class ClipboardMetricsRecorder {
    private let clock = ContinuousClock()
    private let logger = Logger(subsystem: "org.syrup.SyrupApp", category: "Clipboard")
    private let operationID = UUID()

    func measure<Value>(_ stage: ClipboardMetricStage, operation: () throws -> Value) rethrows -> Value {
        let startedAt = clock.now
        do {
            let value = try operation()
            let outcome = (value as? Bool) == false ? "failed" : "success"
            log(stage: stage, startedAt: startedAt, outcome: outcome, value: value)
            return value
        } catch {
            log(stage: stage, startedAt: startedAt, outcome: "failed", value: Optional<PasteboardSnapshot>.none)
            throw error
        }
    }

    private func log<Value>(
        stage: ClipboardMetricStage,
        startedAt: ContinuousClock.Instant,
        outcome: String,
        value: Value
    ) {
        let duration = startedAt.duration(to: clock.now)
        if let snapshot = value as? PasteboardSnapshot {
            logger.info(
                "clipboard_stage=\(stage.rawValue, privacy: .public) operation_id=\(self.operationID.uuidString, privacy: .public) outcome=\(outcome, privacy: .public) duration_ms=\(duration.millisecondsDescription, privacy: .public) snapshot_bytes=\(snapshot.byteCount, privacy: .public) snapshot_skipped_data=\(snapshot.didSkipData, privacy: .public)"
            )
        } else {
            logger.info(
                "clipboard_stage=\(stage.rawValue, privacy: .public) operation_id=\(self.operationID.uuidString, privacy: .public) outcome=\(outcome, privacy: .public) duration_ms=\(duration.millisecondsDescription, privacy: .public)"
            )
        }
    }
}
