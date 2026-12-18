import AppKit
import Testing
@testable import Syrup

@MainActor
struct ClipboardWriterTests {
    @Test
    func writeStoresStringOnInjectedPasteboard() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let writer = ClipboardWriter(pasteboard: pasteboard)
        try writer.write("Good morning")

        #expect(pasteboard.string(forType: .string) == "Good morning")
        #expect(pasteboard.data(forType: ClipboardWriter.transientType) == nil)
    }

    @Test
    func transientWriteAtomicallyStoresStringAndTransientMarkerOnRealPasteboard() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        var isTransient = true
        let writer = ClipboardWriter(pasteboard: pasteboard, marksTransient: { isTransient })
        try writer.write("Private dictation")

        #expect(pasteboard.pasteboardItems?.count == 1)
        #expect(pasteboard.string(forType: .string) == "Private dictation")
        #expect(pasteboard.data(forType: ClipboardWriter.transientType) == Data())

        isTransient = false
        try writer.write("Regular dictation")

        #expect(pasteboard.string(forType: .string) == "Regular dictation")
        #expect(pasteboard.data(forType: ClipboardWriter.transientType) == nil)
    }

    @Test
    func transientPreflightFailureLeavesExistingPasteboardUntouched() {
        for failureMode in [PreflightFailureMode.string, .transientMarker] {
            let pasteboard = FakeClipboardPasteboard(
                storedString: "Existing clipboard",
                setResults: [true]
            )
            let writer = ClipboardWriter(
                pasteboard: pasteboard,
                makeItem: { FailingPasteboardItem(failureMode: failureMode) },
                marksTransient: { true }
            )

            #expect(throws: ClipboardError.writeFailed) {
                try writer.write("New clipboard")
            }

            #expect(pasteboard.clearContentsCount == 0)
            #expect(pasteboard.writeObjectCallCount == 0)
            #expect(pasteboard.storedString == "Existing clipboard")
        }
    }

    @Test
    func failedTransientWriteRestoresPreviousTextAndMarkers() {
        let existing = NSPasteboardItem()
        _ = existing.setString("Secret password", forType: .string)
        _ = existing.setData(Data(), forType: ClipboardWriter.transientType)
        _ = existing.setData(Data(), forType: ClipboardWriter.concealedType)

        let pasteboard = FakeClipboardPasteboard(items: [existing], setResults: [true])
        pasteboard.writeObjectsResults = [false, true]
        let writer = ClipboardWriter(pasteboard: pasteboard, marksTransient: { true })

        #expect(throws: ClipboardError.writeFailed) {
            try writer.write("New clipboard")
        }

        #expect(pasteboard.setStrings.isEmpty)
        #expect(pasteboard.writeObjectCallCount == 2)
        #expect(pasteboard.storedString == "Secret password")
        #expect(pasteboard.firstItemData(for: ClipboardWriter.transientType) == Data())
        #expect(pasteboard.firstItemData(for: ClipboardWriter.concealedType) == Data())
    }

    @Test
    func rollbackPreservesConcealedAndTransientMarkersWithoutCountingAgainstByteLimitOrDidSkipData() {
        let existing = NSPasteboardItem()
        _ = existing.setString("12345678", forType: .string)
        _ = existing.setData(Data(), forType: ClipboardWriter.transientType)
        _ = existing.setData(Data(), forType: ClipboardWriter.concealedType)

        // Exact 8-byte limit: markers must not count against byteCount or trigger didSkipData.
        let snapshot = PasteboardItemSnapshot(existing, remainingByteLimit: 8)
        #expect(snapshot.byteCount == 8)
        #expect(snapshot.didSkipData == false)
        #expect(snapshot.values.map(\.type) == [.string, ClipboardWriter.transientType, ClipboardWriter.concealedType])

        // Adding an unknown custom type still reports didSkipData == true.
        let rich = NSPasteboardItem()
        let customType = NSPasteboard.PasteboardType("org.syrup.Syrup.custom")
        _ = rich.setString("hi", forType: .string)
        _ = rich.setData(Data(), forType: ClipboardWriter.transientType)
        _ = rich.setData(Data([1]), forType: customType)
        let richSnapshot = PasteboardItemSnapshot(rich, remainingByteLimit: 64)
        #expect(richSnapshot.didSkipData == true)
        #expect(richSnapshot.values.map(\.type) == [.string, ClipboardWriter.transientType])

        // Marker-only item without .string is never restorable and reports lost content on failure.
        let markerOnly = NSPasteboardItem()
        _ = markerOnly.setData(Data(), forType: ClipboardWriter.transientType)
        let markerOnlySnapshot = PasteboardItemSnapshot(markerOnly, remainingByteLimit: 64)
        #expect(markerOnlySnapshot.values.isEmpty)
        #expect(markerOnlySnapshot.didSkipData == false)

        let pasteboard = FakeClipboardPasteboard(items: [markerOnly], setResults: [false])
        let writer = ClipboardWriter(pasteboard: pasteboard, snapshotByteLimit: 64)
        #expect(throws: ClipboardError.writeFailedPreviousContentLost) {
            try writer.write("New clipboard")
        }
        #expect(pasteboard.writeObjectCallCount == 0)

        // Plain-text item with markers exceeding the byte limit does not restore orphaned markers.
        let oversized = PasteboardItemSnapshot(existing, remainingByteLimit: 4)
        #expect(oversized.values.isEmpty)
        #expect(oversized.didSkipData == true)
    }

    @Test
    func failedWriteRestoresPreviousString() {
        let pasteboard = FakeClipboardPasteboard(
            storedString: "Previous clipboard",
            setResults: [false]
        )
        let writer = ClipboardWriter(pasteboard: pasteboard)

        #expect(throws: ClipboardError.writeFailed) {
            try writer.write("New clipboard")
        }

        #expect(pasteboard.storedString == "Previous clipboard")
        #expect(pasteboard.setStrings == ["New clipboard"])
        #expect(pasteboard.writeObjectCallCount == 1)
    }

    @Test
    func aRefusedRestoreReportsThePreviousClipboardAsLost() {
        let pasteboard = FakeClipboardPasteboard(
            storedString: "Previous clipboard",
            setResults: [false]
        )
        pasteboard.writeObjectsResult = false
        let writer = ClipboardWriter(pasteboard: pasteboard)

        #expect(throws: ClipboardError.writeFailedPreviousContentLost) {
            try writer.write("New clipboard")
        }
        #expect(pasteboard.writeObjectCallCount == 1)
    }

    @Test
    func failedWriteDoesNotRestoreUnsupportedNonStringItem() {
        let customType = NSPasteboard.PasteboardType("org.syrup.Syrup.test")
        let data = Data([1, 2, 3, 4])
        let item = NSPasteboardItem()
        _ = item.setData(data, forType: customType)
        let pasteboard = FakeClipboardPasteboard(
            items: [item],
            setResults: [false]
        )
        let writer = ClipboardWriter(pasteboard: pasteboard)

        #expect(throws: ClipboardError.writeFailedPreviousContentLost) {
            try writer.write("New clipboard")
        }

        #expect(pasteboard.firstItemData(for: customType) == nil)
        #expect(pasteboard.writeObjectCallCount == 0)
    }

    @Test
    func failedWriteRestoresTextFromMixedRichItem() {
        let customType = NSPasteboard.PasteboardType("org.syrup.Syrup.mixed-test")
        let item = NSPasteboardItem()
        _ = item.setString("Previous text", forType: .string)
        _ = item.setData(Data([1, 2, 3, 4]), forType: customType)
        let pasteboard = FakeClipboardPasteboard(
            items: [item],
            setResults: [false]
        )
        let writer = ClipboardWriter(pasteboard: pasteboard, snapshotByteLimit: 64)

        // The text came back; only formatting was dropped, which most real copies carry.
        #expect(throws: ClipboardError.writeFailed) {
            try writer.write("New clipboard")
        }

        #expect(pasteboard.storedString == "Previous text")
        #expect(pasteboard.firstItemData(for: customType) == nil)
        #expect(pasteboard.writeObjectCallCount == 1)
    }

    @Test
    func writeDoesNotRequestPromisedRichDataDuringSnapshot() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let customType = NSPasteboard.PasteboardType("org.syrup.Syrup.promised-large-test")
        let provider = CountingPasteboardItemDataProvider(data: Data(repeating: 7, count: 16))
        let item = NSPasteboardItem()
        #expect(item.setDataProvider(provider, forTypes: [customType]))
        #expect(pasteboard.writeObjects([item]))
        #expect(provider.provideCallCount == 0)

        let writer = ClipboardWriter(pasteboard: pasteboard, snapshotByteLimit: 8)

        try writer.write("New clipboard")

        #expect(provider.provideCallCount == 0)
        #expect(pasteboard.string(forType: .string) == "New clipboard")
    }

    @Test
    func failedWriteDoesNotSnapshotLargeUnsupportedExistingPasteboard() {
        let customType = NSPasteboard.PasteboardType("org.syrup.Syrup.large-test")
        let largeData = Data(repeating: 7, count: 16)
        let item = NSPasteboardItem()
        _ = item.setData(largeData, forType: customType)
        let pasteboard = FakeClipboardPasteboard(
            items: [item],
            setResults: [false]
        )
        let writer = ClipboardWriter(pasteboard: pasteboard, snapshotByteLimit: 8)

        #expect(throws: ClipboardError.writeFailedPreviousContentLost) {
            try writer.write("New clipboard")
        }

        #expect(pasteboard.pasteboardItems?.isEmpty == true)
        #expect(pasteboard.writeObjectCallCount == 0)
    }

    @Test
    func failedWriteDoesNotRestoreOversizedTextSnapshot() {
        let pasteboard = FakeClipboardPasteboard(
            storedString: "This text is too large for the tiny test snapshot limit.",
            setResults: [false]
        )
        let writer = ClipboardWriter(pasteboard: pasteboard, snapshotByteLimit: 8)

        #expect(throws: ClipboardError.writeFailedPreviousContentLost) {
            try writer.write("New clipboard")
        }

        #expect(pasteboard.pasteboardItems?.isEmpty == true)
        #expect(pasteboard.writeObjectCallCount == 0)
    }

    @Test
    func anItemPastTheLimitIsLostButTheItemsThatFitComeBack() {
        let small = NSPasteboardItem(), large = NSPasteboardItem(), after = NSPasteboardItem()
        _ = small.setString("note", forType: .string)
        _ = large.setString(String(repeating: "x", count: 100), forType: .string)
        _ = after.setString("tail", forType: .string)
        let pasteboard = FakeClipboardPasteboard(items: [small, large, after], setResults: [false])
        let writer = ClipboardWriter(pasteboard: pasteboard, snapshotByteLimit: 16)

        #expect(throws: ClipboardError.writeFailedPreviousContentLost) {
            try writer.write("New clipboard")
        }
        #expect(pasteboard.pasteboardItems?.map { $0.string(forType: .string) } == ["note", "tail"])
    }

    @Test
    func failedWriteRestoresTextWhenExistingPasteboardIsWithinSnapshotLimit() {
        let pasteboard = FakeClipboardPasteboard(
            storedString: "Small previous text",
            setResults: [false]
        )
        let writer = ClipboardWriter(pasteboard: pasteboard, snapshotByteLimit: 64)

        #expect(throws: ClipboardError.writeFailed) {
            try writer.write("New clipboard")
        }

        #expect(pasteboard.storedString == "Small previous text")
        #expect(pasteboard.writeObjectCallCount == 1)
    }
}

@MainActor
private final class FakeClipboardPasteboard: ClipboardPasteboard {
    var pasteboardItems: [NSPasteboardItem]?
    private(set) var clearContentsCount = 0
    private(set) var setStrings: [String] = []
    private(set) var writeObjectCallCount = 0
    var writeObjectsResult = true
    var writeObjectsResults: [Bool] = []
    private var setResults: [Bool]

    init(storedString: String?, setResults: [Bool]) {
        let item = NSPasteboardItem()
        if let storedString {
            _ = item.setString(storedString, forType: .string)
            self.pasteboardItems = [item]
        } else {
            self.pasteboardItems = []
        }
        self.setResults = setResults
    }

    init(items: [NSPasteboardItem], setResults: [Bool]) {
        self.pasteboardItems = items
        self.setResults = setResults
    }

    var storedString: String? {
        pasteboardItems?.first?.string(forType: .string)
    }

    func clearContents() -> Int {
        clearContentsCount += 1
        pasteboardItems = []
        return 1
    }

    func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) -> Bool {
        setStrings.append(string)
        let result = setResults.isEmpty ? true : setResults.removeFirst()
        if result {
            let item = NSPasteboardItem()
            _ = item.setString(string, forType: dataType)
            pasteboardItems = [item]
        }
        return result
    }

    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        writeObjectCallCount += 1
        let result = writeObjectsResults.isEmpty ? writeObjectsResult : writeObjectsResults.removeFirst()
        guard result else { return false }
        pasteboardItems = objects.compactMap { object in
            guard let item = object as? NSPasteboardItem else { return nil }
            return Self.copy(item)
        }
        return true
    }

    func firstItemData(for type: NSPasteboard.PasteboardType) -> Data? {
        pasteboardItems?.first?.data(forType: type)
    }

    private static func copy(_ item: NSPasteboardItem) -> NSPasteboardItem {
        let copiedItem = NSPasteboardItem()
        for type in item.types {
            guard let data = item.data(forType: type) else { continue }
            _ = copiedItem.setData(data, forType: type)
        }
        return copiedItem
    }
}

private final class CountingPasteboardItemDataProvider: NSObject, NSPasteboardItemDataProvider {
    private let data: Data
    private let lock = NSLock()
    private var count = 0

    init(data: Data) {
        self.data = data
    }

    var provideCallCount: Int {
        lock.withLock {
            count
        }
    }

    func pasteboard(
        _ pasteboard: NSPasteboard?,
        item: NSPasteboardItem,
        provideDataForType type: NSPasteboard.PasteboardType
    ) {
        lock.withLock {
            count += 1
        }
        item.setData(data, forType: type)
    }
}

private enum PreflightFailureMode {
    case string
    case transientMarker
}

private final class FailingPasteboardItem: NSPasteboardItem {
    private let failureMode: PreflightFailureMode

    init(failureMode: PreflightFailureMode) {
        self.failureMode = failureMode
        super.init()
    }

    required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) {
        self.failureMode = .string
        super.init(pasteboardPropertyList: propertyList, ofType: type)
    }

    override func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        if failureMode == .string { return false }
        return super.setString(string, forType: type)
    }

    override func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool {
        if failureMode == .transientMarker, type == ClipboardWriter.transientType { return false }
        return super.setData(data, forType: type)
    }
}
