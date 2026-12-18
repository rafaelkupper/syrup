import Foundation

struct DictationRecord: Identifiable, Equatable, Sendable, Codable {
    enum Outcome: Equatable, Sendable, Codable {
        case success
        case failed(message: String)
    }

    typealias TransformationSnapshot = Syrup.TransformationSnapshot

    let id: UUID
    let finishedAt: Date
    let transcript: String
    let output: String?
    let transformation: TransformationSnapshot
    let outcome: Outcome
    let provider: TranslationProvider?
    let openAIProfileID: UUID?
    /// Seconds from releasing the hotkey to the clipboard write. Nil for runs without a release, and for history saved by older builds.
    let duration: TimeInterval?
    /// True only when this record came from a local Transcribe-only run (not a contextual workflow with an unknown provider).
    let isTranscribeOnly: Bool

    init(
        id: UUID,
        finishedAt: Date,
        transcript: String,
        output: String?,
        transformation: TransformationSnapshot,
        outcome: Outcome,
        provider: TranslationProvider? = nil,
        openAIProfileID: UUID? = nil,
        duration: TimeInterval? = nil,
        isTranscribeOnly: Bool? = nil
    ) {
        self.id = id
        self.finishedAt = finishedAt
        self.transcript = transcript
        self.output = output
        self.transformation = transformation
        self.outcome = outcome
        self.provider = provider
        self.openAIProfileID = provider == .openAICompatible ? openAIProfileID : nil
        self.duration = duration
        self.isTranscribeOnly = (isTranscribeOnly ?? true) && Self.matchesTranscribeShape(
            outcome: outcome,
            transcript: transcript,
            output: output,
            transformation: transformation,
            provider: provider
        )
    }

    var canUseTranscriptFallback: Bool {
        guard case .failed = outcome else { return false }

        return switch transformation {
        case .revision, .contextual:
            false
        case .translation, .polish, .custom:
            true
        }
    }

    var canRetry: Bool {
        guard case .failed = outcome else { return false }

        return switch transformation {
        case .contextual: false
        case .translation, .polish, .custom, .revision: true
        }
    }

    var canCopyFromHistory: Bool {
        if case .failed = outcome, case .contextual = transformation {
            false
        } else {
            true
        }
    }

    var canRetryWithOriginalProvider: Bool {
        canRetry && provider != nil
    }

    func canRetryWithOriginalProvider(in profiles: ProviderProfileList) -> Bool {
        guard canRetryWithOriginalProvider else { return false }
        guard let openAIProfileID else { return true }
        return profiles.profile(id: openAIProfileID) != nil
    }

    var copyableOutput: String? {
        guard canCopyFromHistory,
              let output,
              output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return nil
        }
        return output
    }

    var copyableTranscript: String? {
        guard canCopyFromHistory,
              transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return nil
        }
        return transcript
    }

    var reprocessableTranscript: String? {
        guard transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return nil
        }
        return switch transformation {
        case .translation, .polish, .custom:
            transcript
        case .contextual:
            isTranscribeOnly ? transcript : nil
        case .revision:
            nil
        }
    }

    private static func matchesTranscribeShape(
        outcome: Outcome,
        transcript: String,
        output: String?,
        transformation: TransformationSnapshot,
        provider: TranslationProvider?
    ) -> Bool {
        guard outcome == .success,
              provider == nil,
              case .contextual(_, let instruction) = transformation,
              instruction.isEmpty,
              transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              let output,
              output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return false
        }
        return true
    }
}

extension DictationRecord {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        finishedAt = try container.decode(Date.self, forKey: .finishedAt)
        transcript = try container.decode(String.self, forKey: .transcript)
        output = try container.decodeIfPresent(String.self, forKey: .output)
        transformation = try container.decode(TransformationSnapshot.self, forKey: .transformation)
        outcome = try container.decode(Outcome.self, forKey: .outcome)
        provider = try container.decodeProviderIfPresent(forKey: .provider)
        let decodedProfileID = try container.decodeIfPresent(UUID.self, forKey: .openAIProfileID)
        openAIProfileID = provider == .openAICompatible ? decodedProfileID : nil
        duration = try container.decodeIfPresent(TimeInterval.self, forKey: .duration)
        let hasRawProviderKey = container.contains(.provider)
        let explicitTranscribeOnly = try container.decodeIfPresent(Bool.self, forKey: .isTranscribeOnly)
        isTranscribeOnly = (explicitTranscribeOnly ?? true)
            && hasRawProviderKey == false
            && Self.matchesTranscribeShape(
                outcome: outcome,
                transcript: transcript,
                output: output,
                transformation: transformation,
                provider: provider
            )
    }
}

/// Decodes one history record, or nil when this build cannot read it, so one record never costs
/// the whole file.
struct LossyDictationRecord: Decodable {
    let record: DictationRecord?

    init(from decoder: any Decoder) throws {
        record = try? DictationRecord(from: decoder)
    }
}
