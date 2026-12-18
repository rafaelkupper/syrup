import Foundation

struct GlossaryTerm: Identifiable, Equatable, Sendable, Codable {
    let id: UUID
    var term: String
    var mishearings: [String]

    init(id: UUID = UUID(), term: String, mishearings: [String] = []) {
        self.id = id
        self.term = term
        self.mishearings = mishearings
    }

    fileprivate var normalized: GlossaryTerm? {
        let normalizedTerm = Self.normalizedText(term)
        guard normalizedTerm.isEmpty == false else { return nil }

        return GlossaryTerm(
            id: id,
            term: normalizedTerm,
            mishearings: mishearings
                .map(Self.normalizedText)
                .filter { $0.isEmpty == false }
        )
    }

    /// Ends trimmed and every inner run of whitespace, line breaks included, made one space. A term
    /// is a word or phrase, so it renders as one line of the prompt's vocabulary block.
    static func normalizedText(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

struct GlossaryList: Equatable, Codable {
    /// How many terms reach a prompt or a recognizer's vocabulary. Longer lists are cut, and
    /// Settings says so.
    static let maximumUsedTerms = 100

    enum Validation: Equatable {
        case valid
        case empty
        case duplicate
    }

    static let currentVersion = 1

    var version: Int
    var terms: [GlossaryTerm]

    init(version: Int = currentVersion, terms: [GlossaryTerm] = []) {
        self.version = version
        self.terms = Self.normalize(terms)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        terms = Self.normalize(try container.decode([GlossaryTerm].self, forKey: .terms))
    }

    @discardableResult
    mutating func append(_ term: GlossaryTerm) -> Bool {
        let previousCount = terms.count
        terms = Self.normalize(terms + [term])
        return terms.count > previousCount
    }

    mutating func update(
        id: UUID,
        term: String,
        mishearings: [String]
    ) {
        guard let index = terms.firstIndex(where: { $0.id == id }) else { return }
        terms[index].term = term
        terms[index].mishearings = mishearings
        terms = Self.normalize(terms)
    }

    mutating func remove(id: UUID) {
        terms.removeAll { $0.id == id }
    }

    func validation(for candidate: String, excluding excludedID: UUID? = nil) -> Validation {
        let normalizedCandidate = GlossaryTerm.normalizedText(candidate)
        guard normalizedCandidate.isEmpty == false else { return .empty }

        let comparisonKey = normalizedCandidate.lowercased()
        let isDuplicate = terms.contains { term in
            if let excludedID, term.id == excludedID {
                return false
            }
            return term.term.lowercased() == comparisonKey
        }
        return isDuplicate ? .duplicate : .valid
    }

    /// Deterministic local replacements derived from the first `maximumUsedTerms` glossary entries.
    /// Skips canonical terms, `protecting` vocabulary entries, and everyday words in `excluding`
    /// unless the heard form is a compound split of its target term (e.g. "type script" -> "TypeScript").
    func mishearingCorrections(
        protecting: [String] = [],
        excluding: Set<String> = [],
        limit: Int = ReplacementList.maximumUsed
    ) -> [Correction] {
        guard limit > 0 else { return [] }
        let usedTerms = terms.prefix(Self.maximumUsedTerms)
        let protectedKeys = Set(usedTerms.map { $0.term.lowercased() })
            .union(protecting.map { GlossaryTerm.normalizedText($0).lowercased() })
        let excludedKeys = Set(excluding.map { GlossaryTerm.normalizedText($0).lowercased() })
        var seenHeard: Set<String> = []
        var result: [Correction] = []
        for term in usedTerms {
            for rawForm in term.mishearings {
                let form = GlossaryTerm.normalizedText(rawForm)
                guard form.isEmpty == false else { continue }
                let key = form.lowercased()
                guard protectedKeys.contains(key) == false else { continue }
                if excludedKeys.contains(key),
                   Self.isCompoundSplit(form, of: term.term) == false {
                    continue
                }
                guard seenHeard.insert(key).inserted else { continue }
                result.append(Correction(heard: form, replacement: term.term))
                if result.count == limit {
                    return result
                }
            }
        }
        return result
    }

    static func isCompoundSplit(_ form: String, of term: String) -> Bool {
        let strip: (String) -> String = { text in
            text.filter { $0 != " " && $0 != "-" }.lowercased()
        }
        return strip(form) == strip(term)
    }

    private static func normalize(_ terms: [GlossaryTerm]) -> [GlossaryTerm] {
        var seenTerms: Set<String> = []

        return terms.compactMap { term in
            guard let normalized = term.normalized else { return nil }
            let comparisonKey = normalized.term.lowercased()
            guard seenTerms.insert(comparisonKey).inserted else { return nil }
            return normalized
        }
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case terms
    }
}
