import Foundation
import Testing
@testable import Syrup

/// Searching text folded once must find exactly what searching the original text finds.
struct HistorySearchIndexTests {
    /// Characters that case, accent, or width folding changes, or that join their neighbors.
    private static let pieces = [
        "a", "A", "b", "s", "S", "ss", "k", "K", "f", "i", "fi", "st", "1", "e", "é", "É", "e\u{301}",
        "ß", "ẞ", "ſ", "\u{212A}", "ﬁ", "ﬃ", "İ", "ı", "Å", "\u{212B}", "ø", "ł", "Σ", "ς", "Ａ", "ａ", "Ǆ", "²", "½",
        "ã", "ç", "ü", "Ж", "й", "-", "'", "’", "“", "—", ".",
        "ｶﾞ", "ｶ", "カ", "ガ", "ﾞ", "ば", "は", "日", "ไ", "ำ", "한", "\u{1112}\u{1161}\u{11AB}", "क", "ि", "ع", "َ",
        "👩‍💻", "👩", "👍🏽", "👍", "🏽", "\u{1F1E7}", "\u{1F1F7}", "\u{200D}", "\u{FE0F}", "\u{301}", "\u{600}", "\u{0}", "\n",
    ]

    @Test func findsWhatSearchingTheOriginalTextFinds() {
        var random = SeededRandom(seed: 1)
        var matches = 0
        for _ in 0..<50 {
            let texts = (0..<5).map { _ in Self.text(length: 1...12, using: &random) }
            let records = texts.map { Self.record($0, output: Self.text(length: 0...6, using: &random)) }
            let index = HistorySearchIndex()
            for _ in 0..<12 {
                let query = Self.query(from: texts, using: &random)
                let expected = Self.searchOriginals(records, query: query).map(\.id)
                matches += expected.isEmpty ? 0 : 1
                #expect(
                    HistoryBrowser.filter(records, query: query, index: index).map(\.id) == expected,
                    "query \(Self.scalars(query)), texts \(texts.map(Self.scalars))"
                )
            }
        }
        #expect(matches > 130)
    }

    @Test(arguments: [
        ("Reunião às 9h", "REUNIAO as", true),
        ("die große Straße", "strasse", true),
        ("die große Straße", "GROSSE", true),
        // Half of a character that folds into two does not match, as before.
        ("Maß", "mas", false),
        ("ＡＢＣ １２３", "abc 123", true),
        ("ｶｷ", "カキ", true),
        ("İstanbul", "istanbul", true),
        ("ok 👍🏽", "👍", true),
        // After a line break, a skin tone or a halfwidth voicing mark is a character of its own.
        ("ok\n🏽", "🏽", true),
        ("カ\nﾞ", "ﾞ", true),
        ("naïve café", "naive cafe", true),
        ("plain text", "plain missing", false),
    ])
    func foldsCaseAccentsAndWidth(text: String, query: String, isFound: Bool) {
        let records = [Self.record(text)]
        #expect(Self.searchOriginals(records, query: query).isEmpty != isFound)
        #expect(HistoryBrowser.filter(records, query: query).isEmpty != isFound)
    }

    @Test func typingFoldsEachResultOnce() {
        let index = HistorySearchIndex()
        let records = [Self.record("Olá, João", output: "Hello, João"), Self.record("Plain words")]
        #expect(HistoryBrowser.filter(records, query: "jo", index: index).map(\.id) == [records[0].id])
        // Held here, so text folded again could not land at the same address.
        let folded = index.entries
        #expect(folded.count == 2)

        #expect(HistoryBrowser.filter(records, query: "joao", index: index).map(\.id) == [records[0].id])
        #expect(HistoryBrowser.filter(records, query: "", index: index) == records)
        #expect(HistoryBrowser.filter(records, query: "words", index: index).map(\.id) == [records[1].id])

        for record in records {
            #expect(index.entries[record.id]?.map(Self.address) == folded[record.id]?.map(Self.address))
        }
    }

    @Test func aChangedResultIsFoldedAgain() {
        let index = HistorySearchIndex()
        let id = UUID()
        let before = Self.record("first words", id: id)
        let after = Self.record("second words", id: id)
        #expect(HistoryBrowser.filter([before], query: "first", index: index) == [before])

        #expect(HistoryBrowser.filter([after], query: "first", index: index).isEmpty)
        #expect(HistoryBrowser.filter([after], query: "second", index: index) == [after])
    }

    /// The text of a removed result does not stay in memory, whether or not a search is under way.
    @Test func removedResultsAreForgotten() {
        let index = HistorySearchIndex()
        let records = [Self.record("one"), Self.record("two"), Self.record("three")]
        _ = HistoryBrowser.filter(records, query: "o", index: index)
        #expect(Set(index.entries.keys) == Set(records.map(\.id)))

        _ = HistoryBrowser.filter(Array(records.dropFirst()), query: "o", index: index)
        #expect(Set(index.entries.keys) == [records[1].id, records[2].id])
        _ = HistoryBrowser.filter([records[2]], query: " ", index: index)
        #expect(Set(index.entries.keys) == [records[2].id])
        index.removeAll()
        #expect(index.entries.isEmpty)
    }

    private static func address(_ text: SearchText) -> UnsafePointer<UInt8>? {
        text.folded.withUnsafeBufferPointer(\.baseAddress)
    }

    /// A part of one of the texts, as written or changed the way a person may type it.
    private static func query(from texts: [String], using random: inout SeededRandom) -> String {
        let scalars = Array(texts.randomElement(using: &random)!.unicodeScalars)
        let start = Int.random(in: scalars.indices, using: &random)
        let end = min(scalars.count, start + Int.random(in: 1...4, using: &random))
        var part = String.UnicodeScalarView()
        part.append(contentsOf: scalars[start..<end])
        let text = String(part)
        return [
            text, text.uppercased(), text.lowercased(), text.precomposedStringWithCompatibilityMapping,
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil),
            text + " " + pieces.randomElement(using: &random)!,
        ].randomElement(using: &random)!
    }

    private static func text(length: ClosedRange<Int>, using random: inout SeededRandom) -> String {
        (0..<Int.random(in: length, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
    }

    private static func scalars(_ text: String) -> String {
        text.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
    }

    private static func record(_ transcript: String, output: String? = nil, id: UUID = UUID()) -> DictationRecord {
        DictationRecord(
            id: id,
            finishedAt: Date(timeIntervalSince1970: 1_800_000_000),
            transcript: transcript,
            output: output,
            transformation: .custom(workflowName: "Tidy", instruction: "Tidy up"),
            outcome: .success
        )
    }

    /// History search as it was before the text was folded once.
    private static func searchOriginals(_ records: [DictationRecord], query: String) -> [DictationRecord] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard terms.isEmpty == false else { return records }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return records.filter { record in
            let fields = [record.output ?? "", record.transcript, record.transformation.displayName]
            return terms.allSatisfy { term in
                fields.contains { field in
                    field.range(of: term, options: options) != nil
                }
            }
        }
    }
}
