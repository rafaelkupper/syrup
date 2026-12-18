import Foundation

enum SpeechEngine: String, CaseIterable, Identifiable, Sendable, Codable {
    case apple
    case parakeetUltra = "parakeet_ultra"
    case parakeetRedux = "parakeet_redux"
    case cohereTranscribe2Nano = "cohere_transcribe_2_nano"
    case cohereTranscribe2 = "cohere_transcribe_2"
    case nemotronStreaming = "nemotron_streaming_3_5"
    case parakeetUnifiedEN = "parakeet_unified_en"
    case canaryFlash = "canary_180m_flash"
    case senseVoiceSmall = "sensevoice_small"
    case paraformerLargeZh = "paraformer_large_zh"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .apple:
            "Apple"
        case .parakeetUltra:
            "Parakeet Ultra"
        case .parakeetRedux:
            "Parakeet Redux"
        case .cohereTranscribe2Nano:
            "Cohere Transcribe 2.0 Nano"
        case .cohereTranscribe2:
            "Cohere Transcribe 2.0"
        case .nemotronStreaming:
            "Nemotron Streaming 3.5"
        case .parakeetUnifiedEN:
            "Parakeet Unified EN 0.6B"
        case .canaryFlash:
            "Canary 180M Flash"
        case .senseVoiceSmall:
            "SenseVoice Small"
        case .paraformerLargeZh:
            "Paraformer Large (Chinese)"
        }
    }

    var tradeoff: String {
        switch self {
        case .apple:
            "Built into macOS. No download."
        case .parakeetUltra:
            "Runs on this Mac. The fewest errors on real Portuguese recordings of any model here. Apple shows the live preview."
        case .parakeetRedux:
            "Runs on this Mac. A third of Ultra's download, with a few more errors and a slower finish. Its first load after download takes several minutes. Apple shows the live preview."
        case .cohereTranscribe2Nano:
            "Runs on this Mac. Fast, compact 450M multilingual model across 14 languages. Apple shows the live preview."
        case .cohereTranscribe2:
            "Runs on this Mac. Full FP16 Cohere model across 14 languages. Large download and higher memory use. Apple shows the live preview."
        case .nemotronStreaming:
            "Runs on this Mac and shows its own words as you speak, in 28 languages."
        case .parakeetUnifiedEN:
            "Runs on this Mac and shows its own words as you speak. English only."
        case .canaryFlash:
            "Runs on this Mac. Small and quick, in English, German, Spanish, and French. Apple shows the live preview."
        case .senseVoiceSmall:
            "Runs on this Mac. Fast single-pass model for Chinese, Cantonese, English, Japanese, and Korean. Apple shows the live preview."
        case .paraformerLargeZh:
            "Runs on this Mac. Non-autoregressive specialist for Mandarin Chinese and English. Apple shows the live preview."
        }
    }

    /// One line for the model list.
    var tagline: String {
        switch self {
        case .apple:
            "Built into macOS, no download"
        case .parakeetUltra:
            "Most accurate final text in 25 European languages"
        case .parakeetRedux:
            "Smallest download, 25 European languages"
        case .cohereTranscribe2Nano:
            "Fast, accurate multilingual transcription across 14 languages"
        case .cohereTranscribe2:
            "Highest-capacity Cohere model across 14 languages"
        case .nemotronStreaming:
            "Live multilingual transcription across 28 languages"
        case .parakeetUnifiedEN:
            "Fast, accurate live English transcription"
        case .canaryFlash:
            "Tiny and instant, in four languages"
        case .senseVoiceSmall:
            "Fast single-pass recognition for CJK and English"
        case .paraformerLargeZh:
            "High-accuracy Mandarin Chinese and English recognition"
        }
    }

    /// Streaming engines supply their own live text. Apple then runs only as the fallback.
    var isStreaming: Bool {
        switch self {
        case .apple, .parakeetUltra, .parakeetRedux, .cohereTranscribe2Nano, .cohereTranscribe2,
                .canaryFlash, .senseVoiceSmall, .paraformerLargeZh:
            false
        case .nemotronStreaming, .parakeetUnifiedEN:
            true
        }
    }

    /// Only Apple Speech accepts custom vocabulary hints. Downloaded models ignore them, so voice
    /// runs on those engines apply local glossary `Sounds like` rules instead.
    var takesVocabulary: Bool { self == .apple }

    /// Where the model sits under the shared speech model folder. Nil means nothing to download.
    var modelFolder: String? {
        switch self {
        case .apple:
            nil
        case .parakeetUltra:
            "parakeet-ultra"
        case .parakeetRedux:
            "parakeet-redux"
        case .cohereTranscribe2Nano:
            "cohere-transcribe-2.0-nano-q8"
        case .cohereTranscribe2:
            "cohere-transcribe-2.0-f16"
        case .nemotronStreaming:
            "nemotron-multilingual"
        case .parakeetUnifiedEN:
            "parakeet-unified-en-0.6b"
        case .canaryFlash:
            "canary-180m-flash-coreml"
        case .senseVoiceSmall:
            "sensevoice-small"
        case .paraformerLargeZh:
            "paraformer-large-zh"
        }
    }

    var downloadSize: String? {
        switch self {
        case .apple:
            nil
        case .parakeetUltra:
            "632 MB"
        case .parakeetRedux:
            "220 MB"
        case .cohereTranscribe2Nano:
            "510 MB"
        case .cohereTranscribe2:
            "4.0 GB"
        case .nemotronStreaming:
            "640 MB"
        case .parakeetUnifiedEN:
            "595 MB"
        case .canaryFlash:
            "256 MB"
        case .senseVoiceSmall:
            "230 MB"
        case .paraformerLargeZh:
            "620 MB"
        }
    }

    var languageSummary: String {
        switch self {
        case .apple:
            "Installed languages"
        case .parakeetUltra, .parakeetRedux:
            "\(Self.parakeetLanguageCodes.count) languages"
        case .cohereTranscribe2Nano, .cohereTranscribe2:
            "\(Self.cohereLanguageCodes.count) languages"
        case .nemotronStreaming:
            "\(Self.nemotronLanguageCodes.count) languages"
        case .parakeetUnifiedEN:
            "English"
        case .canaryFlash:
            "4 languages"
        case .senseVoiceSmall:
            "\(Self.senseVoiceLanguageCodes.count) languages"
        case .paraformerLargeZh:
            "\(Self.paraformerLanguageCodes.count) languages"
        }
    }

    /// Five-step bars from real recordings. See docs/verification/2026-11-04-parakeet-ultra-redux.md.
    var measuredScores: (accuracy: Int, speed: Int) {
        switch self {
        case .apple:
            (accuracy: 3, speed: 3)
        case .parakeetUltra:
            (accuracy: 5, speed: 2)
        case .parakeetRedux:
            (accuracy: 4, speed: 1)
        case .cohereTranscribe2Nano, .cohereTranscribe2, .senseVoiceSmall, .paraformerLargeZh:
            (accuracy: 0, speed: 0)
        case .nemotronStreaming:
            (accuracy: 2, speed: 5)
        case .parakeetUnifiedEN:
            (accuracy: 4, speed: 5)
        case .canaryFlash:
            (accuracy: 3, speed: 4)
        }
    }

    /// Parakeet v3's model card languages, which Ultra and Redux keep.
    private static let parakeetLanguageCodes: Set<String> = [
        "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hr", "hu", "it",
        "lt", "lv", "mt", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "uk",
    ]

    /// The 28 languages of the 32 locales NVIDIA lists as transcription-ready or broad-coverage.
    /// The 8 adaptation-ready ones need fine-tuning, so they are left out.
    private static let nemotronLanguageCodes: Set<String> = [
        "ar", "bg", "cs", "da", "de", "en", "es", "et", "fi", "fr", "hi", "hr", "hu", "it",
        "ja", "ko", "nb", "nl", "pl", "pt", "ro", "ru", "sk", "sv", "tr", "uk", "vi", "zh",
    ]

    /// Canary 180M Flash's languages. `CanaryModel.languages` holds the same set for the model itself;
    /// a test keeps the two equal, because Core cannot see the Transcription folder.
    static let canaryLanguageCodes: Set<String> = ["en", "de", "es", "fr"]

    /// Cohere Transcribe 2.0 and 2.0 Nano's 14 supported languages. Kept in sync with
    /// `CohereAsrConfig.Language.allCases` via `SpeechEngineTests`.
    static let cohereLanguageCodes: Set<String> = [
        "ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh",
    ]

    /// SenseVoice Small's core CJK + English languages.
    static let senseVoiceLanguageCodes: Set<String> = ["en", "ja", "ko", "yue", "zh"]

    /// Paraformer Large (Chinese)'s supported languages.
    static let paraformerLanguageCodes: Set<String> = ["en", "zh"]

    /// Workflows saved by 0.9 or earlier may have chosen Parakeet v3, which Ultra replaced.
    init(from decoder: any Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        self = rawValue == Self.retiredParakeetV3 ? .parakeetUltra : SpeechEngine(rawValue: rawValue) ?? .apple
    }

    static let retiredParakeetV3 = "parakeet_v3"
    /// Where 0.9 kept the v3 download, under the shared speech model folder.
    static let retiredParakeetV3Folder = "parakeet-tdt-0.6b-v3"

    static func languageCode(for localeID: String) -> String? {
        Locale(identifier: localeID).language.languageCode?.identifier
    }

    func supports(localeID: String) -> Bool {
        let code = Self.languageCode(for: localeID)
        switch self {
        case .apple:
            return true
        case .parakeetUltra, .parakeetRedux:
            return code.map(Self.parakeetLanguageCodes.contains) ?? false
        case .cohereTranscribe2Nano, .cohereTranscribe2:
            return code.map(Self.cohereLanguageCodes.contains) ?? false
        case .nemotronStreaming:
            return code.map(Self.nemotronLanguageCodes.contains) ?? false
        case .parakeetUnifiedEN:
            return code == "en"
        case .canaryFlash:
            return code.map(Self.canaryLanguageCodes.contains) ?? false
        case .senseVoiceSmall:
            return code.map(Self.senseVoiceLanguageCodes.contains) ?? false
        case .paraformerLargeZh:
            return code.map(Self.paraformerLanguageCodes.contains) ?? false
        }
    }
}
