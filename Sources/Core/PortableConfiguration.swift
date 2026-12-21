import Foundation

enum ConfigurationCodecError: Error, Equatable, Sendable {
    case unreadableFile
    case tooLarge
    case notAConfigurationFile
    case invalidDocument
    case newerVersion
    case tooManyRecords
    case invalidEndpoint
}

/// The portable scalar preferences transferred by configuration export/import.
/// Schema 1 exports omit `modifierTrigger` and `backgroundAudioMode` (exact 31 keys);
/// schema 2 exports include `modifierTrigger` (32 keys);
/// schema 3 exports include both `modifierTrigger` and `backgroundAudioMode` (33 keys).
/// Machine-local paths, devices, privacy opt-ins, and secrets are intentionally excluded.
struct PortablePreferences: Equatable, Sendable, Codable {
    static let schema1HotkeyModes: Set<String> = ["hold", "toggle"]
    static let validHotkeyModes: Set<String> = ["hold", "toggle", "hybrid"]
    static let validModifierTriggers: Set<String> = ["off", "fn", "rightCommand", "rightOption"]
    static let validBackgroundAudioModes: Set<String> = ["keepPlaying", "lower", "mute"]
    static let validSuccessSounds: Set<String> = ["chime", "click", "boop", "drop", "swipe", "ping", "sonar"]
    static let minimumRecordingDurationSeconds = 1
    static let maximumRecordingDurationSeconds = 3600

    var hotkeyMode: String
    var translationProvider: String
    var tonePreset: String
    var successSound: String
    var targetLanguage: String
    var customToneText: String
    var baseURL: String
    var modelName: String
    var codexModel: String
    var claudeModel: String
    var soundVolume: Double
    var maximumRecordingDurationSeconds: Int
    var avoidBluetoothMicrophone: Bool
    var dictateWithFnKey: Bool
    var modifierTrigger: String? = nil
    var lowerOtherAudioWhileRecording: Bool
    var backgroundAudioMode: String? = nil
    var preferFastTranscription: Bool
    var showRecordingCue: Bool
    var showLiveTranscript: Bool
    var includeCommonTechTerms: Bool
    var playSounds: Bool
    var playStartSound: Bool
    var playStopSound: Bool
    var handlesSelfCorrections: Bool
    var handlesSpokenFormatting: Bool
    var transformsOnPause: Bool
    var autoPasteEnabled: Bool
    var markClipboardTransient: Bool
    var streamingDeliveryEnabled: Bool
    var smartSpacingEnabled: Bool
    var matchesSentenceAtCaret: Bool
    var pinDeliveryTarget: Bool

    /// Rejects option-injection leading hyphens and control characters while allowing an empty model name.
    static func isValidCLIModel(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("-") == false else {
            return false
        }
        return value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } == false
    }
}

/// Non-secret portable snapshot of Syrup's workflows, glossary, replacements, provider profiles,
/// and portable preferences (schema 1 through schema 5).
struct PortableConfiguration: Equatable, Sendable, Codable {
    static let formatIdentifier = "syrup-configuration"
    static let baseSchemaVersion = 1
    static let currentSchemaVersion = 5

    static func requiredSchemaVersion(
        for preferences: PortablePreferences,
        workflows: [Workflow] = [],
        categoryRouting: [AppCategory: UUID] = [:],
        websiteRouting: [String: UUID] = [:]
    ) -> Int {
        if websiteRouting.isEmpty == false {
            return currentSchemaVersion
        }
        if categoryRouting.isEmpty == false
            || workflows.contains(where: { $0.examples.isEmpty == false }) {
            return 4
        }
        if preferences.backgroundAudioMode != nil
            || workflows.contains(where: { $0.backgroundAudio != nil }) {
            return 3
        }
        if preferences.hotkeyMode == "hybrid" || preferences.modifierTrigger != nil {
            return 2
        }
        return baseSchemaVersion
    }

    let format: String
    let schemaVersion: Int
    let workflowList: WorkflowList
    let glossaryList: GlossaryList
    let replacementList: ReplacementList
    let providerProfiles: ProviderProfileList
    let preferences: PortablePreferences

    init(
        format: String = Self.formatIdentifier,
        schemaVersion: Int? = nil,
        workflowList: WorkflowList,
        glossaryList: GlossaryList,
        replacementList: ReplacementList,
        providerProfiles: ProviderProfileList,
        preferences: PortablePreferences
    ) {
        self.format = format
        self.schemaVersion = schemaVersion ?? Self.requiredSchemaVersion(
            for: preferences,
            workflows: workflowList.workflows,
            categoryRouting: workflowList.categoryRouting,
            websiteRouting: workflowList.websiteRouting
        )
        self.workflowList = workflowList
        self.glossaryList = glossaryList
        self.replacementList = replacementList
        self.providerProfiles = providerProfiles
        self.preferences = preferences
    }
}
