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

struct GlossaryMergeCounts: Equatable, Sendable {
    var addedTerms: Int = 0
    var updatedTerms: Int = 0
    var existingTerms: Int = 0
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

    /// Additive, idempotent merge keyed by lowercased normalized spelling. Duplicate spellings
    /// within `imported` union their mishearings before applying; existing terms keep their
    /// spelling and ID and append only unseen case-insensitive mishearings.
    @discardableResult
    mutating func merge(_ imported: [ImportedTerm]) -> GlossaryMergeCounts {
        var coalesced: [(key: String, term: String, mishearings: [String], mishearingKeys: Set<String>)] = []
        var coalescedIndices: [String: Int] = [:]

        for entry in imported {
            let normalizedTerm = GlossaryTerm.normalizedText(entry.term)
            guard normalizedTerm.isEmpty == false else { continue }
            let key = normalizedTerm.lowercased()
            let cleanedMishearings = entry.mishearings
                .map(GlossaryTerm.normalizedText)
                .filter { $0.isEmpty == false }

            if let index = coalescedIndices[key] {
                for form in cleanedMishearings {
                    if coalesced[index].mishearingKeys.insert(form.lowercased()).inserted {
                        coalesced[index].mishearings.append(form)
                    }
                }
            } else {
                var keys: Set<String> = []
                let unique = cleanedMishearings.filter { keys.insert($0.lowercased()).inserted }
                coalescedIndices[key] = coalesced.count
                coalesced.append((key, normalizedTerm, unique, keys))
            }
        }

        var existingIndices: [String: Int] = [:]
        for (index, term) in terms.enumerated() {
            existingIndices[term.term.lowercased()] = index
        }

        var counts = GlossaryMergeCounts()
        for entry in coalesced {
            if let index = existingIndices[entry.key] {
                var existingMishearings = Set(terms[index].mishearings.map { $0.lowercased() })
                var addedAny = false
                for form in entry.mishearings where existingMishearings.insert(form.lowercased()).inserted {
                    terms[index].mishearings.append(form)
                    addedAny = true
                }
                if addedAny {
                    counts.updatedTerms += 1
                } else {
                    counts.existingTerms += 1
                }
            } else {
                terms.append(GlossaryTerm(term: entry.term, mishearings: entry.mishearings))
                counts.addedTerms += 1
            }
        }
        return counts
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
