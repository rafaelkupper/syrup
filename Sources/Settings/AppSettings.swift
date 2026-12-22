import CryptoKit
import Foundation
import Observation
import OSLog

enum HotkeyMode: String, CaseIterable, Identifiable, Sendable {
    case hold
    case toggle
    case hybrid

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hold:
            "Hold to talk"
        case .toggle:
            "Press to toggle"
        case .hybrid:
            "Hybrid"
        }
    }
}

@MainActor
@Observable
final class AppSettings {
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let everydayWordChecker: @MainActor (String, String) -> Bool
    /// Whether each "sounds like" form is an everyday word, by locale and form. A trigger reads these
    /// instead of running the spell checker before the microphone opens. Forms are user content, so
    /// this stays in memory and is never logged.
    @ObservationIgnored private var everydayVerdicts: [String: [String: Bool]] = [:]
    @ObservationIgnored private var keepsEverydayVerdictsReady = false
    @ObservationIgnored private var verdictWarmUp: Task<Void, Never>?
    @ObservationIgnored private var isApplyingConfiguration = false
    @ObservationIgnored var onWorkflowListChanged: (() -> Void)?
    @ObservationIgnored var onShowRecordingCueChanged: (() -> Void)?
    @ObservationIgnored var onInteractiveRecordingCueChanged: (() -> Void)?
    @ObservationIgnored var onAutomationAccessChanged: (() -> Void)?
    @ObservationIgnored var onMenuBarLeftClickRecordsChanged: (() -> Void)?
    @ObservationIgnored var onAppAppearanceChanged: (() -> Void)?
    @ObservationIgnored var onShowInDockChanged: (() -> Void)?
    @ObservationIgnored var onSpeechModelIdleTimeoutChanged: (() -> Void)?
    /// The only way to change `persistHistory`.
    @ObservationIgnored private(set) lazy var privacyOptIns = PrivacyOptIns(settings: self)

    var hotkeyMode: HotkeyMode {
        didSet {
            userDefaults.set(hotkeyMode.rawValue, forKey: Self.hotkeyModeKey)
        }
    }
    var dictationLocaleID: String {
        didSet {
            userDefaults.set(dictationLocaleID, forKey: Self.dictationLocaleIDKey)
        }
    }
    var targetLanguage: String {
        didSet {
            userDefaults.set(targetLanguage, forKey: Self.targetLanguageKey)
        }
    }
    var tonePreset: TonePreset {
        didSet {
            userDefaults.set(tonePreset.rawValue, forKey: Self.tonePresetKey)
        }
    }
    var customToneText: String {
        didSet {
            userDefaults.set(customToneText, forKey: Self.customToneTextKey)
        }
    }
    var baseURL: String {
        didSet {
            userDefaults.set(baseURL, forKey: Self.baseURLKey)
        }
    }
    var modelName: String {
        didSet {
            userDefaults.set(modelName, forKey: Self.modelNameKey)
        }
    }
    var translationProvider: TranslationProvider {
        didSet {
            userDefaults.set(translationProvider.rawValue, forKey: Self.translationProviderKey)
        }
    }
    var codexPath: String {
        didSet {
            userDefaults.set(codexPath, forKey: Self.codexPathKey)
        }
    }
    var codexModel: String {
        didSet {
            userDefaults.set(codexModel, forKey: Self.codexModelKey)
        }
    }
    var claudePath: String {
        didSet { userDefaults.set(claudePath, forKey: Self.claudePathKey) }
    }
    var claudeModel: String {
        didSet { userDefaults.set(claudeModel, forKey: Self.claudeModelKey) }
    }
    /// Claude Code's config folder (`CLAUDE_CONFIG_DIR`). Empty means `~/.claude`. An app opened from
    /// Finder never sees the shell's variable, so a non-default login needs this.
    var claudeConfigDirectory: String {
        didSet { userDefaults.set(claudeConfigDirectory, forKey: Self.claudeConfigDirectoryKey) }
    }
    var playSounds: Bool {
        didSet {
            userDefaults.set(playSounds, forKey: Self.playSoundsKey)
        }
    }
    var playStartSound: Bool {
        didSet {
            userDefaults.set(playStartSound, forKey: Self.playStartSoundKey)
        }
    }
    var playStopSound: Bool {
        didSet {
            userDefaults.set(playStopSound, forKey: Self.playStopSoundKey)
        }
    }
    private var storedSoundVolume: Double
    var soundVolume: Double {
        get {
            storedSoundVolume
        }
        set {
            let normalizedVolume = Self.normalizedSoundVolume(newValue)
            storedSoundVolume = normalizedVolume
            userDefaults.set(normalizedVolume, forKey: Self.soundVolumeKey)
        }
    }
    var successSound: SuccessSound {
        didSet {
            userDefaults.set(successSound.rawValue, forKey: Self.successSoundKey)
        }
    }
    private var storedMaximumRecordingDurationSeconds: Int
    var maximumRecordingDurationSeconds: Int {
        get {
            storedMaximumRecordingDurationSeconds
        }
        set {
            let normalizedDuration = Self.normalizedRecordingDuration(newValue)
            storedMaximumRecordingDurationSeconds = normalizedDuration
            userDefaults.set(normalizedDuration, forKey: Self.maximumRecordingDurationSecondsKey)
        }
    }
    var avoidBluetoothMicrophone: Bool {
        didSet { userDefaults.set(avoidBluetoothMicrophone, forKey: Self.avoidBluetoothMicrophoneKey) }
    }
    var raiseMicrophoneVolumeWhileRecording: Bool {
        didSet {
            userDefaults.set(
                raiseMicrophoneVolumeWhileRecording,
                forKey: Self.raiseMicrophoneVolumeWhileRecordingKey
            )
        }
    }
    var selectedMicrophoneID: String {
        didSet {
            userDefaults.set(selectedMicrophoneID, forKey: Self.selectedMicrophoneIDKey)
        }
    }
    var modifierTrigger: ModifierTrigger {
        didSet {
            userDefaults.set(modifierTrigger.rawValue, forKey: Self.modifierTriggerKey)
            userDefaults.set(modifierTrigger == .fn, forKey: Self.dictateWithFnKeyKey)
        }
    }
    var dictateWithFnKey: Bool {
        get { modifierTrigger == .fn }
        set { modifierTrigger = newValue ? .fn : (modifierTrigger == .fn ? .off : modifierTrigger) }
    }
    var keepsUsageStats: Bool {
        didSet { userDefaults.set(keepsUsageStats, forKey: Self.keepsUsageStatsKey) }
    }

    var handlesSelfCorrections: Bool {
        didSet { userDefaults.set(handlesSelfCorrections, forKey: Self.handlesSelfCorrectionsKey) }
    }

    var handlesSpokenFormatting: Bool {
        didSet { userDefaults.set(handlesSpokenFormatting, forKey: Self.handlesSpokenFormattingKey) }
    }

    var backgroundAudioMode: BackgroundAudioMode {
        didSet {
            userDefaults.set(backgroundAudioMode.rawValue, forKey: Self.backgroundAudioModeKey)
            userDefaults.set(backgroundAudioMode != .keepPlaying, forKey: Self.lowerOtherAudioWhileRecordingKey)
        }
    }
    var lowerOtherAudioWhileRecording: Bool { backgroundAudioMode != .keepPlaying }
    var autoPasteEnabled: Bool {
        didSet {
            userDefaults.set(autoPasteEnabled, forKey: Self.autoPasteEnabledKey)
        }
    }
    var markClipboardTransient: Bool {
        didSet {
            userDefaults.set(markClipboardTransient, forKey: Self.markClipboardTransientKey)
        }
    }
    var streamingDeliveryEnabled: Bool {
        didSet {
            userDefaults.set(streamingDeliveryEnabled, forKey: Self.streamingDeliveryEnabledKey)
        }
    }
    var typeInsteadOfPaste: Bool {
        didSet {
            userDefaults.set(typeInsteadOfPaste, forKey: Self.typeInsteadOfPasteKey)
        }
    }
    var smartSpacingEnabled: Bool {
        didSet { userDefaults.set(smartSpacingEnabled, forKey: Self.smartSpacingEnabledKey) }
    }
    var matchesSentenceAtCaret: Bool {
        didSet { userDefaults.set(matchesSentenceAtCaret, forKey: Self.matchesSentenceAtCaretKey) }
    }
    var pinDeliveryTarget: Bool {
        didSet { userDefaults.set(pinDeliveryTarget, forKey: Self.pinDeliveryTargetKey) }
    }
    var preferFastTranscription: Bool {
        didSet { userDefaults.set(preferFastTranscription, forKey: Self.preferFastTranscriptionKey) }
    }
    var transformsOnPause: Bool {
        didSet { userDefaults.set(transformsOnPause, forKey: Self.transformsOnPauseKey) }
    }
    var speechModelIdleTimeout: SpeechModelIdleTimeout {
        didSet {
            userDefaults.set(speechModelIdleTimeout.rawValue, forKey: Self.speechModelIdleMinutesKey)
            if speechModelIdleTimeout != oldValue {
                onSpeechModelIdleTimeoutChanged?()
            }
        }
    }
    var enhanceBatchAudio: Bool {
        didSet { userDefaults.set(enhanceBatchAudio, forKey: Self.enhanceBatchAudioKey) }
    }
    /// Changes only through `PrivacyOptIns`, so nothing can skip deleting the file on opt-out.
    fileprivate(set) var persistHistory: Bool {
        didSet {
            userDefaults.set(persistHistory, forKey: Self.persistHistoryKey)
        }
    }
    private var storedHistoryCapacity: Int
    /// Changes only through `PrivacyOptIns`, so the live history store updates with it.
    fileprivate(set) var historyCapacity: Int {
        get { storedHistoryCapacity }
        set {
            let normalized = HistoryLimits.normalizedCapacity(newValue)
            storedHistoryCapacity = normalized
            userDefaults.set(normalized, forKey: Self.historyCapacityKey)
        }
    }
    private var storedHistoryRetentionDays: Int
    /// Changes only through `PrivacyOptIns`, so the live history store updates with it.
    fileprivate(set) var historyRetentionDays: Int {
        get { storedHistoryRetentionDays }
        set {
            let normalized = HistoryLimits.normalizedRetentionDays(newValue)
            storedHistoryRetentionDays = normalized
            userDefaults.set(normalized, forKey: Self.historyRetentionDaysKey)
        }
    }
    var historyLimits: HistoryLimits {
        if persistHistory {
            HistoryLimits(capacity: historyCapacity, retentionDays: historyRetentionDays)
        } else {
            HistoryLimits(capacity: HistoryStore.defaultCapacity, retentionDays: 0)
        }
    }
    var showRecordingCue: Bool {
        didSet {
            userDefaults.set(showRecordingCue, forKey: Self.showRecordingCueKey)
            if showRecordingCue != oldValue {
                onShowRecordingCueChanged?()
            }
        }
    }
    var interactiveRecordingCue: Bool {
        didSet {
            userDefaults.set(interactiveRecordingCue, forKey: Self.interactiveRecordingCueKey)
            if interactiveRecordingCue != oldValue {
                onInteractiveRecordingCueChanged?()
            }
        }
    }
    var menuBarLeftClickRecords: Bool {
        didSet {
            userDefaults.set(menuBarLeftClickRecords, forKey: Self.menuBarLeftClickRecordsKey)
            if menuBarLeftClickRecords != oldValue {
                onMenuBarLeftClickRecordsChanged?()
            }
        }
    }
    var appAppearance: AppAppearance {
        didSet {
            userDefaults.set(appAppearance.rawValue, forKey: Self.appAppearanceKey)
            if appAppearance != oldValue {
                onAppAppearanceChanged?()
            }
        }
    }
    var showInDock: Bool {
        didSet {
            userDefaults.set(showInDock, forKey: Self.showInDockKey)
            if showInDock != oldValue {
                onShowInDockChanged?()
            }
        }
    }
    var allowDeepLinks: Bool {
        didSet {
            userDefaults.set(allowDeepLinks, forKey: Self.allowDeepLinksKey)
            if allowDeepLinks != oldValue {
                onAutomationAccessChanged?()
            }
        }
    }
    var allowDeepLinksToStartDictation: Bool {
        didSet {
            userDefaults.set(
                allowDeepLinksToStartDictation,
                forKey: Self.allowDeepLinksToStartDictationKey
            )
            if allowDeepLinksToStartDictation != oldValue {
                onAutomationAccessChanged?()
            }
        }
    }
    var allowCommandLine: Bool {
        didSet {
            userDefaults.set(allowCommandLine, forKey: Self.allowCommandLineKey)
            if allowCommandLine != oldValue {
                onAutomationAccessChanged?()
            }
        }
    }
    var automationAccess: AutomationAccess {
        AutomationAccess(
            deepLinks: allowDeepLinks,
            deepLinksStartDictation: allowDeepLinks && allowDeepLinksToStartDictation,
            commandLine: allowCommandLine
        )
    }
    var includeCommonTechTerms: Bool {
        didSet {
            userDefaults.set(includeCommonTechTerms, forKey: Self.includeCommonTechTermsKey)
        }
    }
    var showLiveTranscript: Bool {
        didSet {
            userDefaults.set(showLiveTranscript, forKey: Self.showLiveTranscriptKey)
        }
    }
    var workflowList: WorkflowList {
        didSet {
            persistWorkflowList()
            scheduleVerdictWarmUp()
            onWorkflowListChanged?()
        }
    }
    var glossaryList: GlossaryList {
        didSet {
            persistGlossaryList()
            let used = Set(usedMishearings)
            everydayVerdicts = everydayVerdicts.mapValues { $0.filter { used.contains($0.key) } }
            scheduleVerdictWarmUp()
        }
    }
    var replacementList: ReplacementList {
        didSet {
            persistReplacementList()
        }
    }
    var glossaryProposals: GlossaryProposalList {
        didSet {
            persistGlossaryProposals()
        }
    }
    var providerProfileList: ProviderProfileList {
        didSet {
            persistProviderProfileList()
        }
    }
    var microphonePreferences: MicrophonePreferences {
        didSet {
            persistMicrophonePreferences()
        }
    }
    var configurationImportGeneration: Int = 0
    /// Counts recorded shortcut changes, so every shortcut field checks again for one it shares.
    var shortcutRevision = 0

    init(
        userDefaults: UserDefaults = .standard,
        defaultMicrophoneIDProvider: (() -> String)? = nil,
        everydayWordChecker: @escaping @MainActor (String, String) -> Bool = { phrase, localeID in
            SystemMishearingWordChecker().isEverydayPhrase(phrase, localeID: localeID)
        }
    ) {
        self.userDefaults = userDefaults
        self.everydayWordChecker = everydayWordChecker
        self.hotkeyMode = HotkeyMode(rawValue: userDefaults.string(forKey: Self.hotkeyModeKey) ?? "")
            ?? .hold
        self.dictationLocaleID = Self.resolvedDictationLocaleID(in: userDefaults)
        self.targetLanguage = userDefaults.string(forKey: Self.targetLanguageKey) ?? "English"
        self.tonePreset = TonePreset(rawValue: userDefaults.string(forKey: Self.tonePresetKey) ?? "")
            ?? .neutral
        self.customToneText = userDefaults.string(forKey: Self.customToneTextKey) ?? ""
        self.baseURL = userDefaults.string(forKey: Self.baseURLKey) ?? Self.defaultBaseURL
        self.modelName = userDefaults.string(forKey: Self.modelNameKey) ?? Self.defaultModelName
        self.translationProvider = TranslationProvider(
            rawValue: userDefaults.string(forKey: Self.translationProviderKey) ?? ""
        ) ?? .openAICompatible
        self.codexPath = userDefaults.string(forKey: Self.codexPathKey) ?? ""
        self.codexModel = userDefaults.string(forKey: Self.codexModelKey) ?? Self.defaultCodexModel
        self.claudePath = userDefaults.string(forKey: Self.claudePathKey) ?? ""
        self.claudeModel = userDefaults.string(forKey: Self.claudeModelKey) ?? Self.defaultClaudeModel
        self.claudeConfigDirectory = userDefaults.string(forKey: Self.claudeConfigDirectoryKey) ?? ""
        self.playSounds = userDefaults.object(forKey: Self.playSoundsKey) as? Bool ?? true
        self.playStartSound = userDefaults.object(forKey: Self.playStartSoundKey) as? Bool ?? false
        self.playStopSound = userDefaults.object(forKey: Self.playStopSoundKey) as? Bool ?? false
        self.storedSoundVolume = Self.normalizedSoundVolume(
            userDefaults.object(forKey: Self.soundVolumeKey) as? Double
        )
        self.successSound = SuccessSound(
            rawValue: userDefaults.string(forKey: Self.successSoundKey) ?? ""
        ) ?? .default
        let storedMaximumRecordingDuration = userDefaults.object(
            forKey: Self.maximumRecordingDurationSecondsKey
        ) as? Int
        let normalizedMaximumRecordingDuration = Self.normalizedRecordingDuration(storedMaximumRecordingDuration)
        self.storedMaximumRecordingDurationSeconds = normalizedMaximumRecordingDuration
        if storedMaximumRecordingDuration != normalizedMaximumRecordingDuration {
            userDefaults.set(normalizedMaximumRecordingDuration, forKey: Self.maximumRecordingDurationSecondsKey)
        }
        self.avoidBluetoothMicrophone = userDefaults.object(forKey: Self.avoidBluetoothMicrophoneKey) as? Bool ?? true
        self.raiseMicrophoneVolumeWhileRecording = Self.storedStrictBool(
            forKey: Self.raiseMicrophoneVolumeWhileRecordingKey,
            in: userDefaults
        ) ?? false
        // The app passes the audio catalog's default; Settings itself never queries Core Audio.
        self.selectedMicrophoneID = userDefaults.string(forKey: Self.selectedMicrophoneIDKey)
            ?? defaultMicrophoneIDProvider?()
            ?? ""
        self.modifierTrigger = ModifierTrigger.stored(
            raw: userDefaults.string(forKey: Self.modifierTriggerKey),
            legacyFn: userDefaults.bool(forKey: Self.dictateWithFnKeyKey)
        )
        self.keepsUsageStats = userDefaults.object(forKey: Self.keepsUsageStatsKey) as? Bool ?? true
        // Opt-in: they need a capable model (see TranslationProvider.supportsSpokenEdits).
        self.handlesSelfCorrections = userDefaults.object(forKey: Self.handlesSelfCorrectionsKey) as? Bool ?? false
        self.handlesSpokenFormatting = userDefaults.object(forKey: Self.handlesSpokenFormattingKey) as? Bool ?? false
        self.backgroundAudioMode = BackgroundAudioMode.stored(
            raw: userDefaults.string(forKey: Self.backgroundAudioModeKey),
            legacyLowers: userDefaults.bool(forKey: Self.lowerOtherAudioWhileRecordingKey)
        )
        self.autoPasteEnabled = userDefaults.object(forKey: Self.autoPasteEnabledKey) as? Bool ?? false
        self.markClipboardTransient = userDefaults.object(forKey: Self.markClipboardTransientKey) as? Bool ?? false
        self.streamingDeliveryEnabled = userDefaults.object(
            forKey: Self.streamingDeliveryEnabledKey
        ) as? Bool ?? false
        self.typeInsteadOfPaste = Self.storedStrictBool(
            forKey: Self.typeInsteadOfPasteKey,
            in: userDefaults
        ) ?? false
        self.smartSpacingEnabled = userDefaults.bool(forKey: Self.smartSpacingEnabledKey)
        self.matchesSentenceAtCaret = userDefaults.bool(forKey: Self.matchesSentenceAtCaretKey)
        self.pinDeliveryTarget = userDefaults.object(forKey: Self.pinDeliveryTargetKey) as? Bool ?? true
        self.preferFastTranscription = userDefaults.object(forKey: Self.preferFastTranscriptionKey) as? Bool ?? false
        self.transformsOnPause = userDefaults.object(forKey: Self.transformsOnPauseKey) as? Bool ?? false
        self.speechModelIdleTimeout = Self.storedExactInteger(
            forKey: Self.speechModelIdleMinutesKey,
            in: userDefaults
        ).flatMap(SpeechModelIdleTimeout.init(rawValue:)) ?? .never
        self.enhanceBatchAudio = Self.storedStrictBool(
            forKey: Self.enhanceBatchAudioKey,
            in: userDefaults
        ) ?? false
        self.persistHistory = userDefaults.object(forKey: Self.persistHistoryKey) as? Bool ?? false
        self.storedHistoryCapacity = HistoryLimits.normalizedCapacity(
            Self.storedInteger(forKey: Self.historyCapacityKey, in: userDefaults)
                ?? HistoryLimits.defaultPersistedCapacity
        )
        self.storedHistoryRetentionDays = HistoryLimits.normalizedRetentionDays(
            Self.storedInteger(forKey: Self.historyRetentionDaysKey, in: userDefaults) ?? 0
        )
        self.showRecordingCue = userDefaults.object(forKey: Self.showRecordingCueKey) as? Bool ?? true
        self.interactiveRecordingCue = Self.storedStrictBool(
            forKey: Self.interactiveRecordingCueKey,
            in: userDefaults
        ) ?? false
        self.menuBarLeftClickRecords = Self.storedStrictBool(
            forKey: Self.menuBarLeftClickRecordsKey,
            in: userDefaults
        ) ?? false
        self.appAppearance = userDefaults.string(forKey: Self.appAppearanceKey)
            .flatMap(AppAppearance.init(rawValue:)) ?? .system
        self.showInDock = Self.storedStrictBool(
            forKey: Self.showInDockKey,
            in: userDefaults
        ) ?? false
        self.allowDeepLinks = Self.storedStrictBool(
            forKey: Self.allowDeepLinksKey,
            in: userDefaults
        ) ?? false
        self.allowDeepLinksToStartDictation = Self.storedStrictBool(
            forKey: Self.allowDeepLinksToStartDictationKey,
            in: userDefaults
        ) ?? false
        self.allowCommandLine = Self.storedStrictBool(
            forKey: Self.allowCommandLineKey,
            in: userDefaults
        ) ?? false
        self.includeCommonTechTerms = userDefaults.object(forKey: Self.includeCommonTechTermsKey) as? Bool ?? true
        self.showLiveTranscript = userDefaults.object(forKey: Self.showLiveTranscriptKey) as? Bool ?? true
        self.workflowList = Self.resolvedWorkflowList(in: userDefaults)
        self.glossaryList = Self.resolvedGlossaryList(in: userDefaults)
        self.replacementList = Self.resolvedReplacementList(in: userDefaults)
        self.glossaryProposals = Self.resolvedGlossaryProposals(in: userDefaults)
        self.providerProfileList = Self.resolvedProviderProfileList(in: userDefaults)
        self.microphonePreferences = Self.resolvedMicrophonePreferences(in: userDefaults)
        if userDefaults.object(forKey: Self.selectedMicrophoneIDKey) == nil,
           selectedMicrophoneID.isEmpty == false {
            userDefaults.set(selectedMicrophoneID, forKey: Self.selectedMicrophoneIDKey)
        }
    }

    var toneInstruction: String {
        get {
            tonePreset.instruction(customText: customToneText)
        }
        set {
            if let preset = TonePreset.allCases.first(where: {
                $0 != .custom && $0.instruction() == newValue
            }) {
                tonePreset = preset
                return
            }

            if newValue.isEmpty {
                tonePreset = .neutral
            } else {
                customToneText = newValue
                tonePreset = .custom
            }
        }
    }

    static let dictationDefaultMigrationMarkerKey = "migratedDictationDefaultToPortugueseBrazil"
    static let workflowMigrationMarkerKey = "migratedFlatSettingsToWorkflowListV1"
    static let defaultDictationLocaleID = "pt-BR"
    static let defaultBaseURL = "https://api.openai.com/v1"
    static let defaultModelName = "gpt-4o-mini"
    /// Empty: the signed-in account's default model. Model names differ between plans, so a fixed
    /// default can be rejected (`gpt-5.4-mini` is, for ChatGPT sign-ins).
    static let defaultCodexModel = ""
    static let defaultClaudeModel = "sonnet"
    static let defaultMaximumRecordingDurationSeconds = 120
    static let minimumRecordingDurationSeconds = 1
    static let maximumRecordingDurationSecondsLimit = 3600
    static let defaultSoundVolume = 1.0

    private static let hotkeyModeKey = "hotkeyMode"
    private static let dictationLocaleIDKey = "dictationLocaleID"
    private static let targetLanguageKey = "targetLanguage"
    private static let tonePresetKey = "tonePreset"
    private static let customToneTextKey = "customToneText"
    private static let baseURLKey = "baseURL"
    private static let modelNameKey = "modelName"
    private static let translationProviderKey = "translationProvider"
    private static let codexPathKey = "codexPath"
    private static let codexModelKey = "codexModel"
    private static let claudePathKey = "claudePath"
    private static let claudeModelKey = "claudeModel"
    private static let claudeConfigDirectoryKey = "claudeConfigDirectory"
    private static let selectedMicrophoneIDKey = "selectedMicrophoneID"
    private static let playSoundsKey = "playSounds"
    private static let playStartSoundKey = "playStartSound"
    private static let playStopSoundKey = "playStopSound"
    private static let soundVolumeKey = "soundVolume"
    private static let successSoundKey = "successSound"
    private static let maximumRecordingDurationSecondsKey = "maximumRecordingDurationSeconds"
    private static let autoPasteEnabledKey = "autoPasteEnabled"
    private static let markClipboardTransientKey = "markClipboardTransient"
    private static let streamingDeliveryEnabledKey = "streamingDeliveryEnabled"
    private static let typeInsteadOfPasteKey = "typeInsteadOfPaste"
    private static let persistHistoryKey = "persistHistory"
    private static let historyCapacityKey = "historyCapacity"
    private static let historyRetentionDaysKey = "historyRetentionDays"
    private static let showRecordingCueKey = "showRecordingCue"
    private static let interactiveRecordingCueKey = "interactiveRecordingCue"
    private static let menuBarLeftClickRecordsKey = "menuBarLeftClickRecords"
    private static let appAppearanceKey = "appAppearance"
    private static let showInDockKey = "showInDock"
    private static let allowDeepLinksKey = "allowDeepLinks"
    private static let allowDeepLinksToStartDictationKey = "allowDeepLinksToStartDictation"
    private static let allowCommandLineKey = "allowCommandLine"
    private static let includeCommonTechTermsKey = "includeCommonTechTerms"
    private static let showLiveTranscriptKey = "showLiveTranscript"
    private static let avoidBluetoothMicrophoneKey = "avoidBluetoothMicrophone"
    private static let raiseMicrophoneVolumeWhileRecordingKey = "raiseMicrophoneVolumeWhileRecording"
    private static let modifierTriggerKey = "modifierTrigger"
    private static let dictateWithFnKeyKey = "dictateWithFnKey"
    private static let handlesSelfCorrectionsKey = "handlesSelfCorrections"
    private static let handlesSpokenFormattingKey = "handlesSpokenFormatting"
    private static let keepsUsageStatsKey = "keepsUsageStats"
    private static let backgroundAudioModeKey = "backgroundAudioMode"
    private static let lowerOtherAudioWhileRecordingKey = "lowerOtherAudioWhileRecording"
    private static let matchesSentenceAtCaretKey = "matchesSentenceAtCaret"
    private static let pinDeliveryTargetKey = "pinDeliveryTarget"
    private static let preferFastTranscriptionKey = "preferFastTranscription"
    private static let smartSpacingEnabledKey = "smartSpacingEnabled"
    private static let transformsOnPauseKey = "transformsOnPause"
    private static let speechModelIdleMinutesKey = "speechModelIdleMinutes"
    private static let enhanceBatchAudioKey = "enhanceBatchAudio"
    private static let workflowListKey = "workflowListV3"
    private static let legacyWorkflowListKey = "workflowListV1"
    private static let glossaryListKey = "glossaryV1"
    private static let replacementListKey = "replacementsV1"
    private static let glossaryProposalsKey = "glossaryProposalsV1"
    private static let providerProfilesKey = "providerProfilesV1"
    private static let microphonePreferencesKey = "microphonePreferencesV1"
    private static let logger = Logger(
        subsystem: "org.syrup.SyrupApp",
        category: "Settings"
    )
    private static let englishLocaleIDsToMigrate: Set<String> = [
        "en",
        "en-US",
        "en_US",
    ]

    private static func normalizedRecordingDuration(_ duration: Int?) -> Int {
        min(
            max(duration ?? defaultMaximumRecordingDurationSeconds, minimumRecordingDurationSeconds),
            maximumRecordingDurationSecondsLimit
        )
    }

    static func normalizedSoundVolume(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return defaultSoundVolume }
        return min(max(value, 0.0), 1.0)
    }

    private static func storedInteger(forKey key: String, in userDefaults: UserDefaults) -> Int? {
        guard let number = userDefaults.object(forKey: key) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        return number.intValue
    }

    private static func storedExactInteger(forKey key: String, in userDefaults: UserDefaults) -> Int? {
        guard let number = userDefaults.object(forKey: key) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        return Int(exactly: number.doubleValue)
    }

    private static func storedStrictBool(forKey key: String, in userDefaults: UserDefaults) -> Bool? {
        guard let number = userDefaults.object(forKey: key) as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    private static func resolvedDictationLocaleID(in userDefaults: UserDefaults) -> String {
        let migrationComplete = userDefaults.bool(forKey: dictationDefaultMigrationMarkerKey)
        let persistedLocaleID = userDefaults.string(forKey: dictationLocaleIDKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let persistedLocaleID, persistedLocaleID.isEmpty == false else {
            userDefaults.set(defaultDictationLocaleID, forKey: dictationLocaleIDKey)
            userDefaults.set(true, forKey: dictationDefaultMigrationMarkerKey)
            return defaultDictationLocaleID
        }

        guard migrationComplete == false else {
            return persistedLocaleID
        }

        userDefaults.set(true, forKey: dictationDefaultMigrationMarkerKey)

        guard englishLocaleIDsToMigrate.contains(persistedLocaleID) else {
            return persistedLocaleID
        }

        userDefaults.set(defaultDictationLocaleID, forKey: dictationLocaleIDKey)
        return defaultDictationLocaleID
    }

    var maximumRecordingDurationNanoseconds: UInt64 {
        UInt64(maximumRecordingDurationSeconds) * 1_000_000_000
    }

    var activeWorkflow: Workflow {
        workflowList.activeWorkflow
    }

    func setActiveWorkflowID(_ id: UUID) {
        workflowList.setActiveWorkflowID(id)
    }

    func updateWorkflow(id: UUID, _ update: (inout Workflow) -> Void) {
        workflowList.updateWorkflow(id: id, update)
    }

    /// Checks the active workflow's dictation language against what this Mac can transcribe, and
    /// stores the replacement `findReplacement` returns, if any. The workflow and its language are read
    /// before the check; if that workflow's language changed meanwhile, the replacement is dropped, and
    /// switching workflows meanwhile never moves it onto another one.
    func refreshActiveDictationLocale(findReplacement: (String) async -> String?) async {
        let workflow = activeWorkflow
        guard let replacement = await findReplacement(workflow.dictationLocaleID),
              workflowList.workflows.first(where: { $0.id == workflow.id })?.dictationLocaleID == workflow.dictationLocaleID
        else { return }
        updateWorkflow(id: workflow.id) { $0.dictationLocaleID = replacement }
    }

    @discardableResult
    func addWorkflow(from template: WorkflowTemplate) -> UUID {
        let workflow = template.workflow(dictationLocaleID: activeWorkflow.dictationLocaleID)
        workflowList.append(workflow)
        return workflow.id
    }

    @discardableResult
    func duplicateWorkflow(id: UUID) -> UUID? {
        guard let workflow = workflowList.workflows.first(where: { $0.id == id }) else { return nil }
        var duplicate = Workflow(
            id: UUID(),
            name: "\(workflow.name) Copy",
            kind: workflow.kind,
            dictationLocaleID: workflow.dictationLocaleID,
            translationProvider: workflow.translationProvider,
            openAIProfileID: workflow.openAIProfileID,
            input: workflow.input,
            includeSelectionContext: workflow.includeSelectionContext,
            speechEngine: workflow.speechEngine,
            corrections: workflow.corrections,
            deliveryOverride: workflow.deliveryOverride,
            backgroundAudio: workflow.backgroundAudio,
            examples: workflow.examples
        )
        if duplicate.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            duplicate.name = "Workflow Copy"
        }
        workflowList.append(duplicate)
        return duplicate.id
    }

    func deleteWorkflow(id: UUID) {
        workflowList.deleteWorkflow(id: id)
    }

    func starMicrophone(uid: String, name: String) {
        var updated = microphonePreferences
        updated.star(uid: uid, name: name)
        if updated != microphonePreferences {
            microphonePreferences = updated
        }
    }

    func unstarMicrophone(uid: String) {
        var updated = microphonePreferences
        updated.unstar(uid: uid)
        if updated != microphonePreferences {
            microphonePreferences = updated
        }
    }

    func moveStarredMicrophone(uid: String, by offset: Int) {
        var updated = microphonePreferences
        updated.moveStarred(uid: uid, by: offset)
        if updated != microphonePreferences {
            microphonePreferences = updated
        }
    }

    func excludeMicrophone(uid: String, name: String) {
        var updated = microphonePreferences
        updated.exclude(uid: uid, name: name)
        if updated != microphonePreferences {
            microphonePreferences = updated
        }
        if selectedMicrophoneID == uid, microphonePreferences.excludedUIDs.contains(uid) {
            selectedMicrophoneID = ""
        }
    }

    func includeMicrophone(uid: String) {
        var updated = microphonePreferences
        updated.include(uid: uid)
        if updated != microphonePreferences {
            microphonePreferences = updated
        }
    }

    func refreshRememberedMicrophoneNames(from devices: [AudioInputDevice]) {
        var updated = microphonePreferences
        guard updated.refreshNames(from: devices) else { return }
        microphonePreferences = updated
    }

    func moveWorkflows(fromOffsets source: IndexSet, toOffset destination: Int) {
        var copy = workflowList
        copy.moveWorkflows(fromOffsets: source, toOffset: destination)
        guard copy != workflowList else { return }
        workflowList = copy
    }

    @discardableResult
    func addGlossaryTerm(_ term: GlossaryTerm) -> Bool {
        glossaryList.append(term)
    }

    func updateGlossaryTerm(
        id: UUID,
        term: String,
        mishearings: [String]
    ) {
        glossaryList.update(id: id, term: term, mishearings: mishearings)
    }

    func deleteGlossaryTerm(id: UUID) {
        glossaryList.remove(id: id)
    }

    func importGlossary(from url: URL) throws -> GlossaryImportResult {
        let payload = try GlossaryImport.parse(fileAt: url)
        return try applyGlossaryImport(payload)
    }

    func importGlossary(data: Data, fileExtension: String? = nil) throws -> GlossaryImportResult {
        let payload = try GlossaryImport.parse(data: data, fileExtension: fileExtension)
        return try applyGlossaryImport(payload)
    }

    func applyGlossaryImport(_ payload: GlossaryImport.Payload) throws -> GlossaryImportResult {
        if payload.terms.isEmpty == false,
           hasNewerVersionBlob(forKey: Self.glossaryListKey, currentVersion: GlossaryList.currentVersion) {
            throw GlossaryImportError.protectedByNewerVersion
        }
        if payload.replacements.isEmpty == false,
           hasNewerVersionBlob(forKey: Self.replacementListKey, currentVersion: ReplacementList.currentVersion) {
            throw GlossaryImportError.protectedByNewerVersion
        }

        var nextGlossary = glossaryList
        let termCounts = nextGlossary.merge(payload.terms)

        var nextReplacements = replacementList
        let replacementCounts = nextReplacements.merge(payload.replacements)

        if nextGlossary != glossaryList {
            glossaryList = nextGlossary
        }
        if nextReplacements != replacementList {
            replacementList = nextReplacements
        }

        return GlossaryImportResult(
            addedTerms: termCounts.addedTerms,
            updatedTerms: termCounts.updatedTerms,
            existingTerms: termCounts.existingTerms,
            addedReplacements: replacementCounts.added,
            existingReplacements: replacementCounts.existing,
            skippedRows: payload.skippedRows
        )
    }

    @discardableResult
    func addGlossaryProposal(_ proposal: GlossaryProposal) -> Bool {
        glossaryProposals.addIfNew(proposal, existingGlossary: glossaryList)
    }

    func removeGlossaryProposal(id: UUID) {
        glossaryProposals.removeProposal(id: id)
    }

    func dismissGlossaryProposal(id: UUID) {
        glossaryProposals.dismiss(id: id)
    }

    var providerProfilesAreEditable: Bool {
        hasNewerVersionBlob(
            forKey: Self.providerProfilesKey,
            currentVersion: ProviderProfileList.currentVersion
        ) == false
    }

    @discardableResult
    func addProviderProfile(_ profile: ProviderProfile) -> Bool {
        guard providerProfilesAreEditable else { return false }
        var updated = providerProfileList
        guard updated.add(profile) else { return false }
        providerProfileList = updated
        return true
    }

    @discardableResult
    func updateProviderProfile(_ profile: ProviderProfile) -> Bool {
        guard providerProfilesAreEditable else { return false }
        var updated = providerProfileList
        guard updated.update(profile) else { return false }
        providerProfileList = updated
        return true
    }

    @discardableResult
    func deleteProviderProfile(id: UUID, keychainStore: KeychainStore) throws -> Bool {
        guard providerProfilesAreEditable,
              hasNewerVersionBlob(
                  forKey: Self.workflowListKey,
                  currentVersion: WorkflowList.currentVersion
              ) == false,
              providerProfileList.profile(id: id) != nil
        else {
            return false
        }
        try keychainStore.delete(for: .profile(id))
        var updatedWorkflows = workflowList
        if updatedWorkflows.clearProviderProfile(id: id) {
            workflowList = updatedWorkflows
        }
        return providerProfileList.remove(id: id)
    }

    static func composedSpeechVocabulary(
        glossary: GlossaryList,
        includeCommonTechTerms: Bool,
        limit: Int = GlossaryList.maximumUsedTerms
    ) -> [String] {
        let candidates = glossary.terms.map(\.term)
            + (includeCommonTechTerms ? CommonTechTerms.terms : [])
        var seen: Set<String> = []

        return candidates.filter { term in
            seen.insert(term.lowercased()).inserted
        }
        .prefix(limit)
        .map { $0 }
    }

    func provider(for workflow: Workflow) -> TranslationProvider {
        workflow.translationProvider ?? translationProvider
    }

    func pastesResult(workflowID: UUID) -> Bool {
        workflow(id: workflowID).deliveryOverride.resolvesPaste(global: autoPasteEnabled)
    }

    var pastesForAnyWorkflow: Bool {
        workflowList.workflows.contains { $0.deliveryOverride.resolvesPaste(global: autoPasteEnabled) }
    }

    func dictationOptions(for workflow: Workflow) -> DictationOptions {
        dictationOptions(input: workflow.input, provider: provider(for: workflow))
    }

    /// Selected text is not speech, so a "no wait" or "new line" inside it stays as written.
    /// A provider that can't do spoken edits reliably never gets them, whatever the toggles say.
    func dictationOptions(input: WorkflowInput, provider: TranslationProvider) -> DictationOptions {
        guard input == .voice, provider.supportsSpokenEdits else { return .off }
        return DictationOptions(selfCorrections: handlesSelfCorrections, spokenFormatting: handlesSpokenFormatting)
    }

    /// The settings a run of `workflow` is built from, read at the trigger.
    func runInputs(for workflow: Workflow) -> RunInputs {
        var excludedMishearings: Set<String> = []
        if Self.appliesMishearingsLocally(workflow) {
            for form in usedMishearings where isEverydayWord(form, localeID: workflow.dictationLocaleID) {
                excludedMishearings.insert(form.lowercased())
            }
        }
        return RunInputs(
            workflow: workflow,
            provider: provider(for: workflow),
            glossary: glossaryList,
            dictation: dictationOptions(for: workflow),
            speechVocabulary: Self.composedSpeechVocabulary(
                glossary: glossaryList,
                includeCommonTechTerms: includeCommonTechTerms
            ),
            replacements: replacementList.replacements,
            excludedMishearings: excludedMishearings
        )
    }

    /// A Transcribe workflow has no model to fix a misheard term, and some engines take no vocabulary.
    /// Both replace "sounds like" forms on this Mac, so an everyday word among them is left alone.
    private static func appliesMishearingsLocally(_ workflow: Workflow) -> Bool {
        workflow.input == .voice
            && (workflow.kind.isTranscribeOnly || workflow.speechEngine.takesVocabulary == false)
    }

    private var usedMishearings: [String] {
        glossaryList.terms.prefix(GlossaryList.maximumUsedTerms)
            .flatMap(\.mishearings)
            .map(GlossaryTerm.normalizedText)
    }

    private func isEverydayWord(_ form: String, localeID: String) -> Bool {
        if let verdict = everydayVerdicts[localeID]?[form] { return verdict }
        let verdict = everydayWordChecker(form, localeID)
        everydayVerdicts[localeID, default: [:]][form] = verdict
        return verdict
    }

    /// Checks every form a trigger could need. One check per turn of the main actor, so a long
    /// glossary never holds it.
    func warmEverydayVerdicts() async {
        let localeIDs = Set(
            workflowList.workflows.filter(Self.appliesMishearingsLocally).map(\.dictationLocaleID)
        )
        for localeID in localeIDs {
            for form in usedMishearings where everydayVerdicts[localeID]?[form] == nil {
                guard Task.isCancelled == false else { return }
                _ = isEverydayWord(form, localeID: localeID)
                await Task.yield()
            }
        }
    }

    /// Warms the verdicts soon and again after each glossary or workflow change. Only the running app
    /// asks for this, so a test never starts the system spell checker by itself.
    func keepEverydayVerdictsReady() {
        keepsEverydayVerdictsReady = true
        scheduleVerdictWarmUp()
    }

    private func scheduleVerdictWarmUp() {
        guard keepsEverydayVerdictsReady else { return }
        verdictWarmUp?.cancel()
        verdictWarmUp = Task(priority: .utility) { [weak self] in
            // Typing in Settings changes these lists with every keystroke, and launch has work of its own.
            try? await Task.sleep(for: .seconds(1))
            await self?.warmEverydayVerdicts()
        }
    }

    func workflow(id: UUID?) -> Workflow {
        id.flatMap { id in workflowList.workflows.first { $0.id == id } } ?? activeWorkflow
    }

    func runConfiguration(workflowID: UUID?, contextText: String? = nil) -> RunConfiguration {
        RunConfigurationBuilder.configuration(for: runInputs(for: workflow(id: workflowID)), contextText: contextText)
    }

    private func persistWorkflowList() {
        if persistVersioned(workflowList, version: WorkflowList.currentVersion, forKey: Self.workflowListKey, name: "workflow_list") {
            userDefaults.set(true, forKey: Self.workflowMigrationMarkerKey)
        }
    }

    private func persistGlossaryList() {
        persistVersioned(glossaryList, version: GlossaryList.currentVersion, forKey: Self.glossaryListKey, name: "glossary")
    }

    private func persistReplacementList() {
        persistVersioned(
            replacementList,
            version: ReplacementList.currentVersion,
            forKey: Self.replacementListKey,
            name: "replacements"
        )
    }

    private func persistGlossaryProposals() {
        persistVersioned(
            glossaryProposals, version: GlossaryProposalList.currentVersion,
            forKey: Self.glossaryProposalsKey, name: "glossary_proposals"
        )
    }

    private func persistProviderProfileList() {
        persistVersioned(
            providerProfileList,
            version: ProviderProfileList.currentVersion,
            forKey: Self.providerProfilesKey,
            name: "provider_profiles"
        )
    }

    private func persistMicrophonePreferences() {
        persistVersioned(
            microphonePreferences,
            version: MicrophonePreferences.currentVersion,
            forKey: Self.microphonePreferencesKey,
            name: "microphone_preferences"
        )
    }

    var hasNewerWorkflowBlob: Bool {
        hasNewerVersionBlob(forKey: Self.workflowListKey, currentVersion: WorkflowList.currentVersion)
    }

    var hasAnyNewerVersionBlob: Bool {
        hasNewerWorkflowBlob
            || hasNewerVersionBlob(forKey: Self.glossaryListKey, currentVersion: GlossaryList.currentVersion)
            || hasNewerVersionBlob(forKey: Self.replacementListKey, currentVersion: ReplacementList.currentVersion)
            || hasNewerVersionBlob(forKey: Self.providerProfilesKey, currentVersion: ProviderProfileList.currentVersion)
    }

    func portableConfiguration() throws -> PortableConfiguration {
        guard hasAnyNewerVersionBlob == false else {
            throw ConfigurationTransferError.protectedByNewerVersion
        }
        let requiresSchema5 = workflowList.websiteRouting.isEmpty == false
        let requiresSchema4 = requiresSchema5
            || workflowList.categoryRouting.isEmpty == false
            || workflowList.workflows.contains { $0.examples.isEmpty == false }
        let requiresSchema3 = requiresSchema4
            || backgroundAudioMode == .mute
            || workflowList.workflows.contains { $0.backgroundAudio != nil }
        let requiresSchema2 = requiresSchema3
            || hotkeyMode == .hybrid
            || modifierTrigger == .rightCommand
            || modifierTrigger == .rightOption
        return PortableConfiguration(
            workflowList: workflowList,
            glossaryList: glossaryList,
            replacementList: replacementList,
            providerProfiles: providerProfileList,
            preferences: PortablePreferences(
                hotkeyMode: hotkeyMode.rawValue,
                translationProvider: translationProvider.rawValue,
                tonePreset: tonePreset.rawValue,
                successSound: successSound.rawValue,
                targetLanguage: targetLanguage,
                customToneText: customToneText,
                baseURL: baseURL,
                modelName: modelName,
                codexModel: codexModel,
                claudeModel: claudeModel,
                soundVolume: soundVolume,
                maximumRecordingDurationSeconds: maximumRecordingDurationSeconds,
                avoidBluetoothMicrophone: avoidBluetoothMicrophone,
                dictateWithFnKey: modifierTrigger == .fn,
                modifierTrigger: requiresSchema2 ? modifierTrigger.rawValue : nil,
                lowerOtherAudioWhileRecording: lowerOtherAudioWhileRecording,
                backgroundAudioMode: requiresSchema3 ? backgroundAudioMode.rawValue : nil,
                preferFastTranscription: preferFastTranscription,
                showRecordingCue: showRecordingCue,
                showLiveTranscript: showLiveTranscript,
                includeCommonTechTerms: includeCommonTechTerms,
                playSounds: playSounds,
                playStartSound: playStartSound,
                playStopSound: playStopSound,
                handlesSelfCorrections: handlesSelfCorrections,
                handlesSpokenFormatting: handlesSpokenFormatting,
                transformsOnPause: transformsOnPause,
                autoPasteEnabled: autoPasteEnabled,
                markClipboardTransient: markClipboardTransient,
                streamingDeliveryEnabled: streamingDeliveryEnabled,
                smartSpacingEnabled: smartSpacingEnabled,
                matchesSentenceAtCaret: matchesSentenceAtCaret,
                pinDeliveryTarget: pinDeliveryTarget
            )
        )
    }

    func exportConfigurationData() throws -> Data {
        let configuration = try portableConfiguration()
        do {
            return try ConfigurationCodec.encode(configuration)
        } catch let error as ConfigurationCodecError {
            throw ConfigurationTransferError.codec(error)
        }
    }

    func preflightConfigurationImport(
        _ configuration: PortableConfiguration,
        keychainStore: KeychainStore
    ) throws -> ConfigurationImportSummary {
        do {
            try ConfigurationCodec.validate(configuration)
        } catch let error as ConfigurationCodecError {
            throw ConfigurationTransferError.codec(error)
        }

        guard hasAnyNewerVersionBlob == false else {
            throw ConfigurationTransferError.protectedByNewerVersion
        }

        if Self.trimmedURL(configuration.preferences.baseURL) != Self.trimmedURL(baseURL),
           try Self.hasSecretChecking(.defaultServer, in: keychainStore) {
            throw ConfigurationTransferError.credentialConflict
        }

        var profilesNeedingKeysCount = 0
        for profile in configuration.providerProfiles.profiles {
            if try Self.hasSecretChecking(.profile(profile.id), in: keychainStore) {
                guard let liveProfile = providerProfileList.profile(id: profile.id),
                      Self.trimmedURL(profile.baseURL) == Self.trimmedURL(liveProfile.baseURL)
                else {
                    throw ConfigurationTransferError.credentialConflict
                }
            } else {
                profilesNeedingKeysCount += 1
            }
        }

        return ConfigurationImportSummary(
            workflowCount: configuration.workflowList.workflows.count,
            glossaryTermCount: configuration.glossaryList.terms.count,
            replacementCount: configuration.replacementList.replacements.count,
            providerProfileCount: configuration.providerProfiles.profiles.count,
            profilesNeedingKeysCount: profilesNeedingKeysCount
        )
    }

    @discardableResult
    func applyConfiguration(
        _ configuration: PortableConfiguration,
        keychainStore: KeychainStore
    ) throws -> ConfigurationImportSummary {
        let summary = try preflightConfigurationImport(configuration, keychainStore: keychainStore)

        let preferences = configuration.preferences
        let resolvedModifierTrigger: ModifierTrigger? = if let rawTrigger = preferences.modifierTrigger {
            ModifierTrigger(rawValue: rawTrigger)
        } else {
            preferences.dictateWithFnKey ? .fn : .off
        }
        let resolvedBackgroundAudioMode: BackgroundAudioMode? = if let rawMode = preferences.backgroundAudioMode {
            BackgroundAudioMode(rawValue: rawMode)
        } else {
            preferences.lowerOtherAudioWhileRecording ? .lower : .keepPlaying
        }
        guard let nextHotkeyMode = HotkeyMode(rawValue: preferences.hotkeyMode),
              let nextModifierTrigger = resolvedModifierTrigger,
              let nextBackgroundAudioMode = resolvedBackgroundAudioMode,
              let nextProvider = TranslationProvider(rawValue: preferences.translationProvider),
              let nextTonePreset = TonePreset(rawValue: preferences.tonePreset),
              let nextSuccessSound = SuccessSound(rawValue: preferences.successSound)
        else {
            throw ConfigurationTransferError.codec(.invalidDocument)
        }

        let encoder = JSONEncoder()
        let workflowData: Data
        let glossaryData: Data
        let replacementData: Data
        let profilesData: Data
        do {
            workflowData = try encoder.encode(configuration.workflowList)
            glossaryData = try encoder.encode(configuration.glossaryList)
            replacementData = try encoder.encode(configuration.replacementList)
            profilesData = try encoder.encode(configuration.providerProfiles)
        } catch {
            throw ConfigurationTransferError.codec(.invalidDocument)
        }

        isApplyingConfiguration = true
        defer { isApplyingConfiguration = false }

        userDefaults.set(workflowData, forKey: Self.workflowListKey)
        userDefaults.set(glossaryData, forKey: Self.glossaryListKey)
        userDefaults.set(replacementData, forKey: Self.replacementListKey)
        userDefaults.set(profilesData, forKey: Self.providerProfilesKey)

        workflowList = configuration.workflowList
        glossaryList = configuration.glossaryList
        replacementList = configuration.replacementList
        providerProfileList = configuration.providerProfiles

        hotkeyMode = nextHotkeyMode
        translationProvider = nextProvider
        tonePreset = nextTonePreset
        successSound = nextSuccessSound
        targetLanguage = preferences.targetLanguage
        customToneText = preferences.customToneText
        baseURL = preferences.baseURL
        modelName = preferences.modelName
        codexModel = preferences.codexModel
        claudeModel = preferences.claudeModel
        soundVolume = preferences.soundVolume
        maximumRecordingDurationSeconds = preferences.maximumRecordingDurationSeconds
        avoidBluetoothMicrophone = preferences.avoidBluetoothMicrophone
        modifierTrigger = nextModifierTrigger
        backgroundAudioMode = nextBackgroundAudioMode
        preferFastTranscription = preferences.preferFastTranscription
        showRecordingCue = preferences.showRecordingCue
        showLiveTranscript = preferences.showLiveTranscript
        includeCommonTechTerms = preferences.includeCommonTechTerms
        playSounds = preferences.playSounds
        playStartSound = preferences.playStartSound
        playStopSound = preferences.playStopSound
        handlesSelfCorrections = preferences.handlesSelfCorrections
        handlesSpokenFormatting = preferences.handlesSpokenFormatting
        transformsOnPause = preferences.transformsOnPause
        autoPasteEnabled = preferences.autoPasteEnabled
        markClipboardTransient = preferences.markClipboardTransient
        streamingDeliveryEnabled = preferences.streamingDeliveryEnabled
        smartSpacingEnabled = preferences.smartSpacingEnabled
        matchesSentenceAtCaret = preferences.matchesSentenceAtCaret
        pinDeliveryTarget = preferences.pinDeliveryTarget

        configurationImportGeneration &+= 1
        return summary
    }

    private static func trimmedURL(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasSecretChecking(
        _ account: KeychainStore.Account,
        in keychainStore: KeychainStore
    ) throws -> Bool {
        do {
            return try keychainStore.hasSecret(for: account)
        } catch {
            throw ConfigurationTransferError.secretCheckFailed
        }
    }

    func hasNewerVersionBlob(forKey key: String, currentVersion: Int) -> Bool {
        guard let stored = userDefaults.data(forKey: key),
              let header = try? JSONDecoder().decode(BlobVersion.self, from: stored) else {
            return false
        }
        return header.version > currentVersion
    }

    /// Writes a versioned JSON blob. A blob saved by a newer build loads empty here (the workflow
    /// list loads the default workflow instead, so there is always one to run) and must survive edits
    /// made in this build, so it is never overwritten.
    @discardableResult
    private func persistVersioned<Value: Encodable>(
        _ value: Value, version: Int, forKey key: String, name: String
    ) -> Bool {
        guard isApplyingConfiguration == false else {
            return false
        }
        if let stored = userDefaults.data(forKey: key),
           let header = try? JSONDecoder().decode(BlobVersion.self, from: stored),
           header.version > version {
            Self.logger.notice("settings_persist_skipped blob=\(name, privacy: .public) reason=newer_version")
            return false
        }
        do {
            userDefaults.set(try JSONEncoder().encode(value), forKey: key)
            return true
        } catch {
            Self.logger.error(
                "settings_persist_failed blob=\(name, privacy: .public) code=\((error as NSError).code, privacy: .public)"
            )
            return false
        }
    }

    private static func resolvedGlossaryList(in userDefaults: UserDefaults) -> GlossaryList {
        guard let data = userDefaults.data(forKey: glossaryListKey) else {
            return GlossaryList()
        }

        do {
            let decoded = try JSONDecoder().decode(GlossaryList.self, from: data)
            if decoded.version == GlossaryList.currentVersion { return decoded }
        } catch {
            logger.error("glossary_load_failed code=\((error as NSError).code, privacy: .public)")
        }
        preserveUnusableBlob(data, forKey: glossaryListKey, currentVersion: GlossaryList.currentVersion,
                             name: "glossary", in: userDefaults)
        return GlossaryList()
    }

    private static func resolvedReplacementList(in userDefaults: UserDefaults) -> ReplacementList {
        guard let data = userDefaults.data(forKey: replacementListKey) else {
            return ReplacementList()
        }
        if let decoded = try? JSONDecoder().decode(ReplacementList.self, from: data),
           decoded.version == ReplacementList.currentVersion {
            return decoded
        }
        preserveUnusableBlob(
            data,
            forKey: replacementListKey,
            currentVersion: ReplacementList.currentVersion,
            name: "replacements",
            in: userDefaults
        )
        return ReplacementList()
    }

    private static func resolvedGlossaryProposals(
        in userDefaults: UserDefaults
    ) -> GlossaryProposalList {
        guard let data = userDefaults.data(forKey: glossaryProposalsKey) else {
            return GlossaryProposalList()
        }

        do {
            let decoded = try JSONDecoder().decode(GlossaryProposalList.self, from: data)
            if decoded.version == GlossaryProposalList.currentVersion { return decoded }
        } catch {
            logger.error("glossary_proposals_load_failed code=\((error as NSError).code, privacy: .public)")
        }
        preserveUnusableBlob(data, forKey: glossaryProposalsKey, currentVersion: GlossaryProposalList.currentVersion,
                             name: "glossary_proposals", in: userDefaults)
        return GlossaryProposalList()
    }

    private static func resolvedProviderProfileList(in userDefaults: UserDefaults) -> ProviderProfileList {
        guard let data = userDefaults.data(forKey: providerProfilesKey) else {
            return ProviderProfileList()
        }
        if let decoded = try? JSONDecoder().decode(ProviderProfileList.self, from: data),
           decoded.version == ProviderProfileList.currentVersion {
            return decoded
        }
        preserveUnusableBlob(
            data,
            forKey: providerProfilesKey,
            currentVersion: ProviderProfileList.currentVersion,
            name: "provider_profiles",
            in: userDefaults
        )
        return ProviderProfileList()
    }

    private static func resolvedMicrophonePreferences(in userDefaults: UserDefaults) -> MicrophonePreferences {
        guard let data = userDefaults.data(forKey: microphonePreferencesKey) else {
            return MicrophonePreferences()
        }
        if let decoded = try? JSONDecoder().decode(MicrophonePreferences.self, from: data),
           decoded.version == MicrophonePreferences.currentVersion {
            return decoded
        }
        preserveUnusableBlob(
            data,
            forKey: microphonePreferencesKey,
            currentVersion: MicrophonePreferences.currentVersion,
            name: "microphone_preferences",
            in: userDefaults
        )
        return MicrophonePreferences()
    }

    /// Copies a blob this build cannot use (an older version, or data that does not decode) to a backup
    /// key named by its digest, before the first edit replaces it. The copy is idempotent across launches.
    /// A newer build's blob is left alone: it stays in place, and `persistVersioned` never overwrites it.
    /// Only the newest backup per key is kept, since a backup holds user content (glossary terms,
    /// workflow instructions) that would otherwise outlive the person deleting it from Settings: the
    /// current blob's backup is the newest, so writing it, or finding it already there, removes the
    /// key's others.
    static func preserveUnusableBlob(
        _ data: Data, forKey key: String, currentVersion: Int, name: String, in userDefaults: UserDefaults
    ) {
        if let header = try? JSONDecoder().decode(BlobVersion.self, from: data), header.version > currentVersion {
            return
        }
        let backupKey = unusableBlobBackupKey(for: data, key: key)
        removeUnusableBlobBackups(forKey: key, keeping: backupKey, in: userDefaults)
        guard userDefaults.data(forKey: backupKey) == nil else { return }
        userDefaults.set(data, forKey: backupKey)
        logger.notice("settings_blob_preserved blob=\(name, privacy: .public)")
    }

    private static func removeUnusableBlobBackups(forKey key: String, keeping kept: String, in userDefaults: UserDefaults) {
        for backup in userDefaults.dictionaryRepresentation().keys
        where backup.hasPrefix(key + ".unreadable.") && backup != kept {
            userDefaults.removeObject(forKey: backup)
        }
    }

    static func unusableBlobBackupKey(for data: Data, key: String) -> String {
        let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(key).unreadable.\(digest)"
    }

    private struct BlobVersion: Decodable {
        let version: Int
    }

    private static func resolvedWorkflowList(in userDefaults: UserDefaults) -> WorkflowList {
        let current = userDefaults.data(forKey: workflowListKey)
        let data = current ?? userDefaults.data(forKey: legacyWorkflowListKey)
        if let data,
           let decoded = try? JSONDecoder().decode(WorkflowList.self, from: data),
           (1...WorkflowList.currentVersion).contains(decoded.version) {
            let targetVersion = max(
                decoded.version,
                WorkflowList.requiredVersion(for: decoded.workflows),
                WorkflowList.baseVersion
            )
            var upgraded = decoded
            upgraded.version = targetVersion
            if current == nil || decoded.version != targetVersion,
               let upgradedData = try? JSONEncoder().encode(upgraded) {
                userDefaults.set(upgradedData, forKey: workflowListKey)
            }
            return upgraded
        }

        if let current {
            preserveUnusableBlob(current, forKey: workflowListKey, currentVersion: WorkflowList.currentVersion,
                                 name: "workflow_list", in: userDefaults)
            // A corrupt or older current list falls back to the person's older one, if that still reads,
            // before the default workflow; the first edit saves it. A newer build's list does not: it
            // loads the default workflow, as AGENTS.md says, rather than a stale one.
            let isNewer = (try? JSONDecoder().decode(BlobVersion.self, from: current))
                .map { $0.version > WorkflowList.currentVersion } ?? false
            if isNewer == false,
               let legacy = userDefaults.data(forKey: legacyWorkflowListKey),
               let decoded = try? JSONDecoder().decode(WorkflowList.self, from: legacy),
               (1...WorkflowList.currentVersion).contains(decoded.version) {
                var upgraded = decoded
                upgraded.version = max(
                    decoded.version,
                    WorkflowList.requiredVersion(for: decoded.workflows),
                    WorkflowList.baseVersion
                )
                return upgraded
            }
        }
        let migrated = migratedWorkflowList(in: userDefaults)
        if data == nil {
            if let data = try? JSONEncoder().encode(migrated) {
                userDefaults.set(data, forKey: workflowListKey)
            }
            userDefaults.set(true, forKey: workflowMigrationMarkerKey)
        }
        return migrated
    }

    private static func migratedWorkflowList(in userDefaults: UserDefaults) -> WorkflowList {
        let workflow = Workflow(
            id: UUID(),
            name: "Translate",
            kind: .translation(
                targetLanguage: userDefaults.string(forKey: targetLanguageKey) ?? "English",
                tonePreset: TonePreset(rawValue: userDefaults.string(forKey: tonePresetKey) ?? "") ?? .neutral,
                customToneText: userDefaults.string(forKey: customToneTextKey) ?? ""
            ),
            dictationLocaleID: resolvedDictationLocaleID(in: userDefaults),
            translationProvider: nil
        )
        return WorkflowList(workflows: [workflow])
    }
}

/// The only way to change the history opt-in. Each `AppSettings` makes exactly one, and only this
/// file can set the setting or make another, so there is no second owner without the store.
/// `AppState` attaches the store the opt-out must empty, the app's history store, once when it starts.
@MainActor
final class PrivacyOptIns {
    private unowned let settings: AppSettings
    private var history: HistoryStore?
    private static let logger = Logger(subsystem: "org.syrup.SyrupApp", category: "Settings")

    fileprivate init(settings: AppSettings) {
        self.settings = settings
    }

    /// Once: attaching another store later would let an opt-out miss what the first one kept.
    func attach(history: HistoryStore) {
        precondition(self.history == nil, "The privacy opt-ins already have their store")
        self.history = history
    }

    #if DEBUG
    /// Tests only: lets another `AppState` on the same settings attach its store, standing in for a
    /// relaunch. Release builds cannot re-attach.
    func detachForTesting() {
        history = nil
    }
    #endif

    /// Keep history. The store acts first: turning it off deletes the file, and the setting follows
    /// only if that worked, so it never claims an opt-out it didn't honor. With no store attached,
    /// turning it off is refused: a file from an earlier launch may be on disk, with nothing to delete it.
    func setPersistHistory(_ isEnabled: Bool) async {
        guard let history else {
            if isEnabled || settings.persistHistory == false {
                settings.persistHistory = isEnabled
            } else {
                Self.logger.error("privacy_opt_out_refused setting=persist_history reason=no_store")
            }
            return
        }
        if await history.setPersistenceEnabled(isEnabled) {
            settings.persistHistory = isEnabled
            history.setLimits(settings.historyLimits)
        }
    }

    func setHistoryCapacity(_ capacity: Int) {
        settings.historyCapacity = capacity
        if settings.persistHistory {
            history?.setLimits(settings.historyLimits)
        }
    }

    func setHistoryRetentionDays(_ days: Int) {
        settings.historyRetentionDays = days
        if settings.persistHistory {
            history?.setLimits(settings.historyLimits)
        }
    }
}
