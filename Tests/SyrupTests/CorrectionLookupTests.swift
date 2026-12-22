import Foundation
import Testing
@testable import Syrup

/// `Correction` looks for a rule only where its first word occurs. These check that against the search
/// it replaced, which scanned the whole text for every rule.
struct CorrectionLookupTests {
    /// Characters that case-insensitive search, word boundaries, or grapheme breaking treat specially.
    private static let pieces = [
        "a", "A", "b", "s", "S", "ss", "k", "K", "f", "i", "fi", "st", "1", "2", "e", "é", "e\u{301}",
        "ß", "ẞ", "ſ", "\u{212A}", "ﬁ", "ﬃ", "ﬆ", "ŉ", "ǰ", "İ", "ı", "Å", "\u{212B}", "Σ", "ς", "Ａ", "²", "Ⅷ",
        " ", " ", " ", "\n", "\r\n", "\u{A0}", "-", "_", "'", "’", "'s", "’s", ".", ",",
        "\u{200D}", "\u{AD}", "\u{FE0F}", "\u{301}", "\u{600}", "\u{110BD}", "\u{0}",
        "日", "本", "ไ", "한", "👩‍💻", "1️⃣", "\u{1F1E7}\u{1F1F7}",
    ]

    @Test func picksWhatAFullSearchPicks() {
        var random = SeededRandom(seed: 1)
        var matches = 0
        for _ in 0..<150 {
            let text = Self.text(length: 1...40, using: &random)
            let characters = Array(text)
            let phrases = (0..<4).map { _ in Self.text(length: 1...5, using: &random) } + (0..<6).map { _ in
                let start = Int.random(in: characters.indices, using: &random)
                let end = min(characters.count, start + Int.random(in: 1...6, using: &random))
                let part = String(characters[start..<end])
                return [part, part.uppercased(), part.lowercased(), part.decomposedStringWithCanonicalMapping]
                    .randomElement(using: &random)!
            }
            // The replacements name their rule, so equal results mean equal choices.
            let rules = phrases.enumerated().map { Correction(heard: $1, replacement: "<\($0)>") }

            let expected = FullSearch.apply(rules, to: text)
            matches += expected == text ? 0 : 1
            #expect(
                Correction.apply(rules, to: text) == expected,
                "text \(Self.scalars(text)), rules \(phrases.map(Self.scalars))"
            )
        }
        #expect(matches > 75)
    }

    @Test(arguments: [
        // Case folding turns these into the ASCII letters of the rule.
        ("STRAßE strasse", "strasse", "<> <>"),
        ("\u{212A}ubernetes", "kubernetes", "<>"),
        ("ſwift", "swift", "<>"),
        ("a ﬁle", "file", "a <>"),
        // The combining mark belongs to the letter before it, so this is not the word "cafe".
        ("cafe\u{301} cafe", "cafe", "cafe\u{301} <>"),
        // U+0600 absorbs the next letter, and the two together do not count as one, so a word may follow.
        ("\u{600}xopen open", "open", "\u{600}x<> <>"),
        // The first word ends at a symbol, and the rest of the phrase still has to match.
        ("c++ and c# and C", "c++", "<> and c# and C"),
        ("node.js node.jsx node js", "node.js", "<> node.jsx node js"),
        ("open  code open code", "open code", "open  code <>"),
        // Rules that do not start with an ASCII letter or digit.
        ("add .env and x.env", ".env", "add <> and x<>"),
        ("Ação de ação", "ação", "<> de <>"),
        ("_id and my_id", "_id", "<> and my_id"),
        ("用Cloud写", "用cloud", "<>写"),
    ])
    func findsRulesWhereverTheyMayStart(text: String, heard: String, expected: String) {
        let rules = [Correction(heard: heard, replacement: "<>")]
        #expect(FullSearch.apply(rules, to: text) == expected)
        #expect(Correction.apply(rules, to: text) == expected)
    }

    @Test func aFullListOfRulesPicksWhatAFullSearchPicks() {
        let words = "the team wants to deploy a new build before lunch and review every open request with care".split(separator: " ").map(String.init)
        var random = SeededRandom(seed: 5)
        let text = (0..<150).map { _ in words.randomElement(using: &random)! }.joined(separator: " ") + " service 7's note"
        let rules = (0..<ReplacementList.maximumUsed).map { index in
            Correction(heard: index.isMultiple(of: 5) ? "\(words[index % words.count]) \(words[index / 5 % words.count])" : "service \(index)", replacement: "<\(index)>")
        }
        #expect(Correction.apply(rules, to: text) == FullSearch.apply(rules, to: text))
        #expect(Correction.apply(rules, to: text).contains("<7>'s note"))
    }

    private static func text(length: ClosedRange<Int>, using random: inout SeededRandom) -> String {
        (0..<Int.random(in: length, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
    }

    private static func scalars(_ text: String) -> String {
        text.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
    }
}

/// The matcher as it was before rules were looked up by their first word.
private enum FullSearch {
    private static let unspacedScript = try! NSRegularExpression(
        pattern: #"^[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}\p{Tibetan}]"#
    )

    static func apply(_ corrections: [Correction], to text: String) -> String {
        let selected = matches(corrections, in: text)
        guard !selected.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        for candidate in selected.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            result += text[cursor..<candidate.range.lowerBound]
            result += corrections[candidate.rule].replacement
            cursor = candidate.range.upperBound
        }
        return result + text[cursor...]
    }

    private static func matches(
        _ corrections: [Correction],
        in text: String
    ) -> [(range: Range<String.Index>, rule: Int, length: Int)] {
        guard !corrections.isEmpty else { return [] }
        var candidates: [(range: Range<String.Index>, rule: Int, length: Int)] = []
        for (index, correction) in corrections.enumerated() {
            let phrase = correction.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty else { continue }
            var start = text.startIndex
            while start < text.endIndex,
                  let range = text.range(of: phrase, options: .caseInsensitive, range: start..<text.endIndex) {
                let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
                let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
                let endsAtBoundary = !word(after) || possessiveSuffix(in: text, from: range.upperBound)
                if !(word(phrase.first) && word(before)) && (!word(phrase.last) || endsAtBoundary) {
                    candidates.append((range, index, text.distance(from: range.lowerBound, to: range.upperBound)))
                }
                start = text.index(after: range.lowerBound)
            }
        }
        candidates.sort {
            if $0.length != $1.length { return $0.length > $1.length }
            if $0.range.lowerBound != $1.range.lowerBound { return $0.range.lowerBound < $1.range.lowerBound }
            return $0.rule < $1.rule
        }
        var selected: [(range: Range<String.Index>, rule: Int, length: Int)] = []
        for candidate in candidates where !selected.contains(where: { $0.range.overlaps(candidate.range) }) {
            selected.append(candidate)
        }
        return selected
    }

    private static func possessiveSuffix(in text: String, from index: String.Index) -> Bool {
        guard index < text.endIndex, "'’".contains(text[index]) else { return false }
        let s = text.index(after: index)
        guard s < text.endIndex, text[s].lowercased() == "s" else { return false }
        let end = text.index(after: s)
        return end == text.endIndex || !word(text[end])
    }

    private static func word(_ character: Character?) -> Bool {
        guard let character else { return false }
        let text = String(character)
        if unspacedScript.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { return false }
        return character.isLetter || character.isNumber || "_'’".contains(character)
            || character.unicodeScalars.contains { CharacterSet.nonBaseCharacters.contains($0) }
    }
}
