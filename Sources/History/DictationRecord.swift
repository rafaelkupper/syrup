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
    /// The composed prompt instruction sent to the AI provider, always excluding captured selection
    /// context. Nil for Transcribe-only runs and for history saved by older builds.
    let promptSent: String?
    /// True when this record originated from a read-only local audio/video file transcription.
    /// Always path-free; retrying a failed file record stays copy-only and never auto-pastes.
    let isFileTranscription: Bool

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
        isTranscribeOnly: Bool? = nil,
        promptSent: String? = nil,
        isFileTranscription: Bool = false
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
        let resolvedIsTranscribeOnly = (isTranscribeOnly ?? true) && Self.matchesTranscribeShape(
            outcome: outcome,
            transcript: transcript,
            output: output,
            transformation: transformation,
            provider: provider
        )
        self.isTranscribeOnly = resolvedIsTranscribeOnly
        self.promptSent = Self.normalizedPrompt(promptSent, isTranscribeOnly: resolvedIsTranscribeOnly)
        self.isFileTranscription = isFileTranscription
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

    /// Prompt text available for inspection and copy in History detail: prefers the recorded
    /// `promptSent`, or falls back to `instruction` on legacy `.custom` / `.revision` records.
    /// Always `nil` for Transcribe-only runs and empty prompts.
    var inspectablePrompt: String? {
        guard isTranscribeOnly == false else { return nil }
        if let promptSent,
           promptSent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return promptSent
        }
        return switch transformation {
        case .custom(_, let instruction, _), .revision(_, let instruction):
            instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : instruction
        case .translation, .polish, .contextual:
            nil
        }
    }

    /// True when this record came from a context-bearing or selected-text AI run whose captured
    /// selection was excluded from history and from `promptSent`.
    var promptOmittedSelectionContext: Bool {
        guard isTranscribeOnly == false else { return false }
        if case .contextual = transformation {
            return true
        }
        return false
    }

    private static func normalizedPrompt(_ raw: String?, isTranscribeOnly: Bool) -> String? {
        guard isTranscribeOnly == false,
              let raw,
              raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return nil
        }
        return raw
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
    private enum CodingKeys: String, CodingKey {
        case id
        case finishedAt
        case transcript
        case output
        case transformation
        case outcome
        case provider
        case openAIProfileID
        case duration
        case isTranscribeOnly
        case promptSent
        case isFileTranscription
    }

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
        let resolvedIsTranscribeOnly = (explicitTranscribeOnly ?? true)
            && hasRawProviderKey == false
            && Self.matchesTranscribeShape(
                outcome: outcome,
                transcript: transcript,
                output: output,
                transformation: transformation,
                provider: provider
            )
        isTranscribeOnly = resolvedIsTranscribeOnly
        let decodedPromptSent = try container.decodeIfPresent(String.self, forKey: .promptSent)
        promptSent = Self.normalizedPrompt(decodedPromptSent, isTranscribeOnly: resolvedIsTranscribeOnly)
        isFileTranscription = try container.decodeIfPresent(Bool.self, forKey: .isFileTranscription) ?? false
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(finishedAt, forKey: .finishedAt)
        try container.encode(transcript, forKey: .transcript)
        try container.encodeIfPresent(output, forKey: .output)
        try container.encode(transformation, forKey: .transformation)
        try container.encode(outcome, forKey: .outcome)
        try container.encodeIfPresent(provider, forKey: .provider)
        try container.encodeIfPresent(openAIProfileID, forKey: .openAIProfileID)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encode(isTranscribeOnly, forKey: .isTranscribeOnly)
        try container.encodeIfPresent(promptSent, forKey: .promptSent)
        if isFileTranscription {
            try container.encode(true, forKey: .isFileTranscription)
        }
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
