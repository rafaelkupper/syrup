import Foundation

struct Correction: Codable, Equatable, Sendable {
    var heard: String
    var replacement: String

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

    /// How many replacements `apply` makes. Replacing a word with itself is not a fix.
    static func replacementCount(_ corrections: [Correction], in text: String) -> Int {
        matches(corrections, in: text).filter { text[$0.range] != corrections[$0.rule].replacement }.count
    }

    private static func matches(
        _ corrections: [Correction],
        in text: String
    ) -> [(range: Range<String.Index>, rule: Int, length: Int)] {
        guard !corrections.isEmpty else { return [] }
        let wordStarts = asciiWordStarts(in: text)
        var candidates: [(range: Range<String.Index>, rule: Int, length: Int)] = []
        for (index, correction) in corrections.enumerated() {
            let phrase = correction.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty else { continue }
            func consider(_ range: Range<String.Index>) {
                let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
                let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
                let endsAtBoundary = !word(after) || possessiveSuffix(in: text, from: range.upperBound)
                if !(word(phrase.first) && word(before)) && (!word(phrase.last) || endsAtBoundary) {
                    candidates.append((range, index, text.distance(from: range.lowerBound, to: range.upperBound)))
                }
            }
            if let firstWord = leadingASCIIWord(of: phrase) {
                for start in wordStarts[firstWord] ?? [] {
                    if let range = text.range(
                        of: phrase,
                        options: [.caseInsensitive, .anchored],
                        range: start..<text.endIndex
                    ) {
                        consider(range)
                    }
                }
            } else {
                var start = text.startIndex
                while start < text.endIndex,
                      let range = text.range(of: phrase, options: .caseInsensitive, range: start..<text.endIndex) {
                    consider(range)
                    start = text.index(after: range.lowerBound)
                }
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

    /// The run of ASCII letters and digits a phrase starts with, lowercased. Nil when it starts with
    /// anything else, or when a non-ASCII character touches the run: such a phrase needs the full search.
    private static func leadingASCIIWord(of phrase: String) -> String? {
        var word: [UInt8] = []
        for byte in phrase.utf8 {
            guard byte < 0x80 else { return nil }
            guard isASCIIWordByte(byte) else { break }
            word.append(byte | 0x20)
        }
        return word.isEmpty ? nil : String(decoding: word, as: UTF8.self)
    }

    /// Where each run of ASCII letters and digits starts, keyed by the run in lowercase. A rule that
    /// starts with such a run can only be accepted there: a letter or digit right before a match is
    /// refused, and so is one right after it. Characters that case-insensitive search treats as ASCII
    /// letters, such as "ß" for "ss", count as those letters. Whole characters are read because one
    /// that absorbs the next letter ends the run and is not part of the next one.
    private static func asciiWordStarts(in text: String) -> [String: [String.Index]] {
        var starts: [String: [String.Index]] = [:]
        var word: [UInt8] = []
        var start = text.startIndex
        var index = text.startIndex
        func endWord() {
            guard !word.isEmpty else { return }
            starts[String(decoding: word, as: UTF8.self), default: []].append(start)
            word.removeAll(keepingCapacity: true)
        }
        while index < text.endIndex {
            let character = text[index]
            if word.isEmpty { start = index }
            if let ascii = character.asciiValue {
                if isASCIIWordByte(ascii) { word.append(ascii | 0x20) } else { endWord() }
            } else {
                let folded = String(character).folding(options: .caseInsensitive, locale: nil).utf8
                if folded.allSatisfy(isASCIIWordByte) { word.append(contentsOf: folded) } else { endWord() }
            }
            index = text.index(after: index)
        }
        endWord()
        return starts
    }

    private static func isASCIIWordByte(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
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

struct ReplacementMergeCounts: Equatable, Sendable {
    var added: Int = 0
    var existing: Int = 0
}

struct ReplacementList: Equatable, Sendable, Codable {
    static let currentVersion = 1
    /// How many global replacements reach a run's composed table. Longer lists are cut, and
    /// Settings says so.
    static let maximumUsed = 500

    var version: Int = currentVersion
    var replacements: [Correction] = []

    /// Additive, idempotent merge keyed by lowercased normalized `heard`. New keys append;
    /// existing keys stay untouched and count as already present.
    @discardableResult
    mutating func merge(_ imported: [Correction]) -> ReplacementMergeCounts {
        var existingKeys = Set(replacements.map { GlossaryTerm.normalizedText($0.heard).lowercased() })
        var seenInImport: Set<String> = []
        var counts = ReplacementMergeCounts()
        for item in imported {
            let heard = GlossaryTerm.normalizedText(item.heard)
            let replacement = Self.normalizedReplacement(item.replacement)
            guard heard.isEmpty == false, replacement.isEmpty == false else { continue }
            let key = heard.lowercased()
            guard seenInImport.insert(key).inserted else { continue }
            if existingKeys.insert(key).inserted {
                replacements.append(Correction(heard: heard, replacement: replacement))
                counts.added += 1
            } else {
                counts.existing += 1
            }
        }
        return counts
    }

    /// Trims outer whitespace and normalizes CRLF/CR to LF while preserving inner spacing.
    static func normalizedReplacement(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
