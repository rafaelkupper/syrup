import Foundation

/// Symmetric JSON codec for portable Syrup configurations with bounded reads,
/// header-first version probing, and raw-transport pre-normalization validation.
enum ConfigurationCodec {
    static let maximumBytes = 4_194_304
    static let maximumWorkflows = 500
    static let maximumAppRoutes = 2_000
    static let maximumCategoryRoutes = 2_000
    static let maximumWebsiteRoutes = 2_000
    static let maximumProfiles = ProviderProfileList.maximumProfiles
    static let maximumGlossaryTerms = 5_000
    static let maximumReplacements = 5_000
    static let maximumWorkflowCorrections = 5_000
    static let maximumWorkflowExamplesPerWorkflow = FewShotExample.maximumPerWorkflow
    static let maximumMishearings = 20_000

    static func validate(_ configuration: PortableConfiguration) throws {
        guard configuration.format == PortableConfiguration.formatIdentifier,
              configuration.schemaVersion >= PortableConfiguration.baseSchemaVersion,
              configuration.schemaVersion <= PortableConfiguration.currentSchemaVersion
        else {
            throw ConfigurationCodecError.invalidDocument
        }
        try validateCounts(
            workflowCount: configuration.workflowList.workflows.count,
            appRouteCount: configuration.workflowList.appRouting.count,
            categoryRouteCount: configuration.workflowList.categoryRouting.count,
            websiteRouteCount: configuration.workflowList.websiteRouting.count,
            profileCount: configuration.providerProfiles.profiles.count,
            termCount: configuration.glossaryList.terms.count,
            replacementCount: configuration.replacementList.replacements.count,
            workflowCorrectionCount: configuration.workflowList.workflows.reduce(0) { $0 + $1.corrections.count },
            maxWorkflowExamples: configuration.workflowList.workflows.map(\.examples.count).max() ?? 0,
            mishearingCount: configuration.glossaryList.terms.reduce(0) { $0 + $1.mishearings.count }
        )
        try validate(
            schemaVersion: configuration.schemaVersion,
            workflowVersion: configuration.workflowList.version,
            workflows: configuration.workflowList.workflows,
            activeWorkflowID: configuration.workflowList.activeWorkflowID,
            appRouting: configuration.workflowList.appRouting,
            categoryRouting: configuration.workflowList.categoryRouting,
            hasCategoryRoutingKey: configuration.workflowList.categoryRouting.isEmpty == false,
            websiteRouting: configuration.workflowList.websiteRouting,
            hasWebsiteRoutingKey: configuration.workflowList.websiteRouting.isEmpty == false,
            hasExamplesKey: configuration.workflowList.workflows.contains { $0.examples.isEmpty == false },
            glossaryVersion: configuration.glossaryList.version,
            terms: configuration.glossaryList.terms,
            replacementVersion: configuration.replacementList.version,
            replacements: configuration.replacementList.replacements,
            profileVersion: configuration.providerProfiles.version,
            profiles: configuration.providerProfiles.profiles,
            preferences: configuration.preferences,
            hasModifierTriggerKey: configuration.preferences.modifierTrigger != nil,
            hasBackgroundAudioModeKey: configuration.preferences.backgroundAudioMode != nil
        )
    }

    static func encode(
        _ configuration: PortableConfiguration,
        maximumBytes: Int = maximumBytes
    ) throws -> Data {
        let configuration = withDisplayedProfileNames(configuration)
        try validate(configuration)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(configuration)
        } catch {
            throw ConfigurationCodecError.invalidDocument
        }
        guard data.count <= maximumBytes else {
            throw ConfigurationCodecError.tooLarge
        }
        return data
    }

    /// Settings keeps a blank profile name and shows it as "Untitled profile", but a file with a blank
    /// name is invalid. Exports carry the name Settings shows.
    private static func withDisplayedProfileNames(_ configuration: PortableConfiguration) -> PortableConfiguration {
        var providerProfiles = configuration.providerProfiles
        for var profile in configuration.providerProfiles.profiles {
            profile.name = profile.displayName
            providerProfiles.update(profile)
        }
        return PortableConfiguration(
            format: configuration.format,
            schemaVersion: configuration.schemaVersion,
            workflowList: configuration.workflowList,
            glossaryList: configuration.glossaryList,
            replacementList: configuration.replacementList,
            providerProfiles: providerProfiles,
            preferences: configuration.preferences
        )
    }

    static func decode(
        fileAt url: URL,
        maximumBytes: Int = maximumBytes
    ) throws -> PortableConfiguration {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.isRegularFileKey])
        } catch {
            throw ConfigurationCodecError.unreadableFile
        }
        guard values.isRegularFile == true else {
            throw ConfigurationCodecError.unreadableFile
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ConfigurationCodecError.unreadableFile
        }
        defer { try? handle.close() }

        let data: Data
        do {
            data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        } catch {
            throw ConfigurationCodecError.unreadableFile
        }
        return try decode(data, maximumBytes: maximumBytes)
    }

    static func decode(
        _ data: Data,
        maximumBytes: Int = maximumBytes
    ) throws -> PortableConfiguration {
        guard data.count <= maximumBytes else {
            throw ConfigurationCodecError.tooLarge
        }

        let schemaVersion = try validateHeader(data)

        let raw: RawDocument
        do {
            raw = try JSONDecoder().decode(RawDocument.self, from: data)
        } catch let error as ConfigurationCodecError {
            throw error
        } catch {
            throw ConfigurationCodecError.invalidDocument
        }

        // Validate counts before building normalized structures so normalizers cannot hide overflow.
        try validateCounts(
            workflowCount: raw.workflowList.workflows.count,
            appRouteCount: raw.workflowList.appRouting.count,
            categoryRouteCount: raw.workflowList.categoryRouting?.count ?? 0,
            websiteRouteCount: raw.workflowList.websiteRouting?.count ?? 0,
            profileCount: raw.providerProfiles.profiles.count,
            termCount: raw.glossaryList.terms.count,
            replacementCount: raw.replacementList.replacements.count,
            workflowCorrectionCount: raw.workflowList.workflows.reduce(0) { $0 + ($1.corrections?.count ?? 0) },
            maxWorkflowExamples: raw.workflowList.workflows.map { $0.examples?.count ?? 0 }.max() ?? 0,
            mishearingCount: raw.glossaryList.terms.reduce(0) { $0 + $1.mishearings.count }
        )

        var parsedCategoryRouting: [AppCategory: UUID] = [:]
        if let rawCategoryRouting = raw.workflowList.categoryRouting {
            for (rawCategory, workflowID) in rawCategoryRouting {
                guard let category = AppCategory(rawValue: rawCategory) else {
                    throw ConfigurationCodecError.invalidDocument
                }
                parsedCategoryRouting[category] = workflowID
            }
        }

        var parsedWebsiteRouting: [String: UUID] = [:]
        if let rawWebsiteRouting = raw.workflowList.websiteRouting {
            for (rawPattern, workflowID) in rawWebsiteRouting {
                guard let normalized = WebsiteRoutePattern.normalize(rawPattern),
                      normalized == rawPattern,
                      parsedWebsiteRouting[normalized] == nil
                else {
                    throw ConfigurationCodecError.invalidDocument
                }
                parsedWebsiteRouting[normalized] = workflowID
            }
        }

        let workflows = try raw.workflowList.workflows.map(parseRawWorkflow)
        try validate(
            schemaVersion: schemaVersion,
            workflowVersion: raw.workflowList.version,
            workflows: workflows,
            activeWorkflowID: raw.workflowList.activeWorkflowID,
            appRouting: raw.workflowList.appRouting,
            categoryRouting: parsedCategoryRouting,
            hasCategoryRoutingKey: raw.workflowList.hasCategoryRoutingKey,
            websiteRouting: parsedWebsiteRouting,
            hasWebsiteRoutingKey: raw.workflowList.hasWebsiteRoutingKey,
            hasExamplesKey: raw.workflowList.workflows.contains(where: \.hasExamplesKey),
            glossaryVersion: raw.glossaryList.version,
            terms: raw.glossaryList.terms,
            replacementVersion: raw.replacementList.version,
            replacements: raw.replacementList.replacements,
            profileVersion: raw.providerProfiles.version,
            profiles: raw.providerProfiles.profiles,
            preferences: raw.preferences,
            hasModifierTriggerKey: raw.hasModifierTriggerKey,
            hasBackgroundAudioModeKey: raw.hasBackgroundAudioModeKey
        )

        var workflowList = WorkflowList(
            workflows: workflows,
            activeWorkflowID: raw.workflowList.activeWorkflowID,
            appRouting: raw.workflowList.appRouting,
            categoryRouting: parsedCategoryRouting,
            websiteRouting: parsedWebsiteRouting
        )
        workflowList.version = raw.workflowList.version

        return PortableConfiguration(
            schemaVersion: schemaVersion,
            workflowList: workflowList,
            glossaryList: GlossaryList(
                version: raw.glossaryList.version,
                terms: raw.glossaryList.terms
            ),
            replacementList: ReplacementList(
                version: raw.replacementList.version,
                replacements: raw.replacementList.replacements
            ),
            providerProfiles: ProviderProfileList(profiles: raw.providerProfiles.profiles),
            preferences: raw.preferences
        )
    }

    // MARK: - Header probing

    private static func validateHeader(_ data: Data) throws -> Int {
        let header: HeaderProbe
        do {
            header = try JSONDecoder().decode(HeaderProbe.self, from: data)
        } catch {
            throw ConfigurationCodecError.invalidDocument
        }

        if header.format == nil, header.hasTermsKey {
            throw ConfigurationCodecError.notAConfigurationFile
        }
        guard header.format == PortableConfiguration.formatIdentifier else {
            throw ConfigurationCodecError.invalidDocument
        }
        guard let schemaVersion = header.schemaVersion,
              schemaVersion >= PortableConfiguration.baseSchemaVersion
        else {
            throw ConfigurationCodecError.invalidDocument
        }
        if schemaVersion > PortableConfiguration.currentSchemaVersion {
            throw ConfigurationCodecError.newerVersion
        }
        if let workflowVersion = header.workflowListVersion, workflowVersion > WorkflowList.currentVersion {
            throw ConfigurationCodecError.newerVersion
        }
        if let glossaryVersion = header.glossaryListVersion, glossaryVersion > GlossaryList.currentVersion {
            throw ConfigurationCodecError.newerVersion
        }
        if let replacementVersion = header.replacementListVersion,
           replacementVersion > ReplacementList.currentVersion {
            throw ConfigurationCodecError.newerVersion
        }
        if let profilesVersion = header.providerProfilesVersion,
           profilesVersion > ProviderProfileList.currentVersion {
            throw ConfigurationCodecError.newerVersion
        }
        return schemaVersion
    }

    // MARK: - Raw workflow parsing

    private static func parseRawWorkflow(_ raw: RawWorkflow) throws -> Workflow {
        let kind: WorkflowKind
        switch raw.kind {
        case .translation(let targetLanguage, let rawTone, let customToneText):
            guard let tonePreset = TonePreset(rawValue: rawTone) else {
                throw ConfigurationCodecError.invalidDocument
            }
            kind = .translation(
                targetLanguage: targetLanguage,
                tonePreset: tonePreset,
                customToneText: customToneText
            )
        case .polish(let rawIntensity, let rawTone, let customToneText):
            guard let tonePreset = TonePreset(rawValue: rawTone) else {
                throw ConfigurationCodecError.invalidDocument
            }
            let intensity: PolishIntensity
            if let rawIntensity {
                guard let parsed = PolishIntensity(rawValue: rawIntensity) else {
                    throw ConfigurationCodecError.invalidDocument
                }
                intensity = parsed
            } else {
                intensity = .standard
            }
            kind = .polish(
                intensity: intensity,
                tonePreset: tonePreset,
                customToneText: customToneText
            )
        case .custom(let instruction, let enforceOutputContract):
            kind = .custom(instruction: instruction, enforceOutputContract: enforceOutputContract)
        case .transcribeOnly(let cleanup, let spokenSymbols):
            kind = .transcribeOnly(cleanup: cleanup, spokenSymbols: spokenSymbols ?? false)
        }

        let provider: TranslationProvider?
        if let rawProvider = raw.translationProvider {
            guard let parsed = TranslationProvider(rawValue: rawProvider) else {
                throw ConfigurationCodecError.invalidDocument
            }
            provider = parsed
        } else {
            provider = nil
        }

        let input: WorkflowInput
        if let rawInput = raw.input {
            guard let parsed = WorkflowInput(rawValue: rawInput) else {
                throw ConfigurationCodecError.invalidDocument
            }
            input = parsed
        } else {
            input = .voice
        }

        let includeSelectionContext = raw.includeSelectionContext ?? false

        let speechEngine: SpeechEngine
        if let rawEngine = raw.speechEngine {
            guard let parsed = SpeechEngine(rawValue: rawEngine) else {
                throw ConfigurationCodecError.invalidDocument
            }
            speechEngine = parsed
        } else {
            speechEngine = .apple
        }

        let deliveryOverride: WorkflowDeliveryOverride
        if let rawDelivery = raw.deliveryOverride {
            guard let parsed = WorkflowDeliveryOverride(rawValue: rawDelivery) else {
                throw ConfigurationCodecError.invalidDocument
            }
            deliveryOverride = parsed
        } else {
            deliveryOverride = .inherit
        }

        let backgroundAudio: BackgroundAudioMode?
        if let rawBackgroundAudio = raw.backgroundAudio {
            guard let parsed = BackgroundAudioMode(rawValue: rawBackgroundAudio) else {
                throw ConfigurationCodecError.invalidDocument
            }
            backgroundAudio = parsed
        } else {
            backgroundAudio = nil
        }

        if kind.isTranscribeOnly {
            guard input == .voice,
                  includeSelectionContext == false,
                  provider == nil
            else {
                throw ConfigurationCodecError.invalidDocument
            }
        }

        if input == .selection {
            guard backgroundAudio == nil else {
                throw ConfigurationCodecError.invalidDocument
            }
        }

        if raw.openAIProfileID != nil {
            guard provider == .openAICompatible else {
                throw ConfigurationCodecError.invalidDocument
            }
        }

        let examples = raw.examples ?? []
        if examples.isEmpty == false {
            guard kind.isCustom else {
                throw ConfigurationCodecError.invalidDocument
            }
        }

        guard speechEngine.supports(localeID: raw.dictationLocaleID) else {
            throw ConfigurationCodecError.invalidDocument
        }

        return Workflow(
            id: raw.id,
            name: raw.name,
            kind: kind,
            dictationLocaleID: raw.dictationLocaleID,
            translationProvider: provider,
            openAIProfileID: raw.openAIProfileID,
            input: input,
            includeSelectionContext: includeSelectionContext,
            speechEngine: speechEngine,
            corrections: raw.corrections ?? [],
            deliveryOverride: deliveryOverride,
            backgroundAudio: backgroundAudio,
            examples: examples
        )
    }

    // MARK: - Symmetric validation

    private static func validateCounts(
        workflowCount: Int,
        appRouteCount: Int,
        categoryRouteCount: Int,
        websiteRouteCount: Int,
        profileCount: Int,
        termCount: Int,
        replacementCount: Int,
        workflowCorrectionCount: Int,
        maxWorkflowExamples: Int,
        mishearingCount: Int
    ) throws {
        guard workflowCount <= maximumWorkflows,
              appRouteCount <= maximumAppRoutes,
              categoryRouteCount <= maximumCategoryRoutes,
              websiteRouteCount <= maximumWebsiteRoutes,
              profileCount <= maximumProfiles,
              termCount <= maximumGlossaryTerms,
              replacementCount <= maximumReplacements,
              workflowCorrectionCount <= maximumWorkflowCorrections,
              maxWorkflowExamples <= maximumWorkflowExamplesPerWorkflow,
              mishearingCount <= maximumMishearings
        else {
            throw ConfigurationCodecError.tooManyRecords
        }
    }

    private static func validate(
        schemaVersion: Int,
        workflowVersion: Int,
        workflows: [Workflow],
        activeWorkflowID: UUID,
        appRouting: [String: UUID],
        categoryRouting: [AppCategory: UUID],
        hasCategoryRoutingKey: Bool,
        websiteRouting: [String: UUID],
        hasWebsiteRoutingKey: Bool,
        hasExamplesKey: Bool,
        glossaryVersion: Int,
        terms: [GlossaryTerm],
        replacementVersion: Int,
        replacements: [Correction],
        profileVersion: Int,
        profiles: [ProviderProfile],
        preferences: PortablePreferences,
        hasModifierTriggerKey: Bool,
        hasBackgroundAudioModeKey: Bool
    ) throws {
        guard workflows.isEmpty == false,
              workflowVersion >= WorkflowList.baseVersion,
              workflowVersion <= WorkflowList.currentVersion,
              workflowVersion >= WorkflowList.requiredVersion(for: workflows),
              glossaryVersion == GlossaryList.currentVersion,
              replacementVersion == ReplacementList.currentVersion,
              profileVersion == ProviderProfileList.currentVersion
        else {
            throw ConfigurationCodecError.invalidDocument
        }
        if schemaVersion < 3 {
            guard workflows.contains(where: { $0.backgroundAudio != nil }) == false else {
                throw ConfigurationCodecError.invalidDocument
            }
        }
        if schemaVersion < 4 {
            guard hasExamplesKey == false,
                  hasCategoryRoutingKey == false,
                  workflows.contains(where: { $0.examples.isEmpty == false }) == false,
                  categoryRouting.isEmpty
            else {
                throw ConfigurationCodecError.invalidDocument
            }
        }
        if schemaVersion < 5 {
            guard hasWebsiteRoutingKey == false,
                  websiteRouting.isEmpty
            else {
                throw ConfigurationCodecError.invalidDocument
            }
        }

        var profileIDs: Set<UUID> = []
        for profile in profiles {
            guard profileIDs.insert(profile.id).inserted,
                  profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            else {
                throw ConfigurationCodecError.invalidDocument
            }
            guard OpenAIEndpoint.isValidEndpointURL(profile.baseURL),
                  profile.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            else {
                throw ConfigurationCodecError.invalidEndpoint
            }
        }

        var workflowIDs: Set<UUID> = []
        for workflow in workflows {
            guard workflowIDs.insert(workflow.id).inserted,
                  workflow.dictationLocaleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            else {
                throw ConfigurationCodecError.invalidDocument
            }
            if let profileID = workflow.openAIProfileID {
                guard workflow.translationProvider == .openAICompatible,
                      profileIDs.contains(profileID)
                else {
                    throw ConfigurationCodecError.invalidDocument
                }
            }
            if workflow.examples.isEmpty == false {
                guard workflow.kind.isCustom else {
                    throw ConfigurationCodecError.invalidDocument
                }
                var exampleIDs: Set<UUID> = []
                for example in workflow.examples {
                    guard exampleIDs.insert(example.id).inserted else {
                        throw ConfigurationCodecError.invalidDocument
                    }
                }
            }
        }

        guard workflowIDs.contains(activeWorkflowID) else {
            throw ConfigurationCodecError.invalidDocument
        }
        for (bundleID, workflowID) in appRouting {
            guard bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  workflowIDs.contains(workflowID)
            else {
                throw ConfigurationCodecError.invalidDocument
            }
        }
        for (_, workflowID) in categoryRouting {
            guard workflowIDs.contains(workflowID) else {
                throw ConfigurationCodecError.invalidDocument
            }
        }
        for (pattern, workflowID) in websiteRouting {
            guard WebsiteRoutePattern.normalize(pattern) == pattern,
                  workflowIDs.contains(workflowID)
            else {
                throw ConfigurationCodecError.invalidDocument
            }
        }

        var termIDs: Set<UUID> = []
        for term in terms {
            guard termIDs.insert(term.id).inserted else {
                throw ConfigurationCodecError.invalidDocument
            }
        }
        let normalizedGlossary = GlossaryList(version: GlossaryList.currentVersion, terms: terms)
        guard normalizedGlossary.terms == terms else {
            throw ConfigurationCodecError.invalidDocument
        }

        try validatePreferences(
            preferences,
            schemaVersion: schemaVersion,
            hasModifierTriggerKey: hasModifierTriggerKey,
            hasBackgroundAudioModeKey: hasBackgroundAudioModeKey
        )
    }

    private static func validatePreferences(
        _ preferences: PortablePreferences,
        schemaVersion: Int,
        hasModifierTriggerKey: Bool,
        hasBackgroundAudioModeKey: Bool
    ) throws {
        if schemaVersion == PortableConfiguration.baseSchemaVersion {
            guard PortablePreferences.schema1HotkeyModes.contains(preferences.hotkeyMode),
                  hasModifierTriggerKey == false,
                  hasBackgroundAudioModeKey == false
            else {
                throw ConfigurationCodecError.invalidDocument
            }
        } else if schemaVersion == 2 {
            guard PortablePreferences.validHotkeyModes.contains(preferences.hotkeyMode),
                  let trigger = preferences.modifierTrigger,
                  PortablePreferences.validModifierTriggers.contains(trigger),
                  preferences.dictateWithFnKey == (trigger == ModifierTrigger.fn.rawValue),
                  hasBackgroundAudioModeKey == false
            else {
                throw ConfigurationCodecError.invalidDocument
            }
        } else {
            guard PortablePreferences.validHotkeyModes.contains(preferences.hotkeyMode),
                  let trigger = preferences.modifierTrigger,
                  PortablePreferences.validModifierTriggers.contains(trigger),
                  preferences.dictateWithFnKey == (trigger == ModifierTrigger.fn.rawValue),
                  let backgroundMode = preferences.backgroundAudioMode,
                  PortablePreferences.validBackgroundAudioModes.contains(backgroundMode),
                  preferences.lowerOtherAudioWhileRecording == (backgroundMode != BackgroundAudioMode.keepPlaying.rawValue)
            else {
                throw ConfigurationCodecError.invalidDocument
            }
        }

        guard TranslationProvider(rawValue: preferences.translationProvider) != nil,
              TonePreset(rawValue: preferences.tonePreset) != nil,
              PortablePreferences.validSuccessSounds.contains(preferences.successSound),
              PortablePreferences.isValidCLIModel(preferences.codexModel),
              PortablePreferences.isValidCLIModel(preferences.claudeModel),
              preferences.soundVolume.isFinite,
              preferences.soundVolume >= 0.0,
              preferences.soundVolume <= 1.0,
              preferences.maximumRecordingDurationSeconds >= PortablePreferences.minimumRecordingDurationSeconds,
              preferences.maximumRecordingDurationSeconds <= PortablePreferences.maximumRecordingDurationSeconds
        else {
            throw ConfigurationCodecError.invalidDocument
        }

        guard OpenAIEndpoint.isValidEndpointURL(preferences.baseURL),
              preferences.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        else {
            throw ConfigurationCodecError.invalidEndpoint
        }
    }

    // MARK: - Raw transport models

    private struct HeaderProbe: Decodable {
        let format: String?
        let schemaVersion: Int?
        let hasTermsKey: Bool
        let workflowListVersion: Int?
        let glossaryListVersion: Int?
        let replacementListVersion: Int?
        let providerProfilesVersion: Int?

        private enum CodingKeys: String, CodingKey {
            case format
            case schemaVersion
            case terms
            case workflowList
            case glossaryList
            case replacementList
            case providerProfiles
        }

        private enum VersionKeys: String, CodingKey {
            case version
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            format = try? container.decodeIfPresent(String.self, forKey: .format)
            schemaVersion = try? container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            hasTermsKey = container.contains(.terms)
            workflowListVersion = Self.decodeVersion(in: container, forKey: .workflowList)
            glossaryListVersion = Self.decodeVersion(in: container, forKey: .glossaryList)
            replacementListVersion = Self.decodeVersion(in: container, forKey: .replacementList)
            providerProfilesVersion = Self.decodeVersion(in: container, forKey: .providerProfiles)
        }

        private static func decodeVersion(
            in container: KeyedDecodingContainer<CodingKeys>,
            forKey key: CodingKeys
        ) -> Int? {
            guard let nested = try? container.nestedContainer(keyedBy: VersionKeys.self, forKey: key) else {
                return nil
            }
            return try? nested.decodeIfPresent(Int.self, forKey: .version)
        }
    }

    private struct RawDocument: Decodable {
        let workflowList: RawWorkflowList
        let glossaryList: RawGlossaryList
        let replacementList: RawReplacementList
        let providerProfiles: RawProviderProfileList
        let preferences: PortablePreferences
        let hasModifierTriggerKey: Bool
        let hasBackgroundAudioModeKey: Bool

        private enum CodingKeys: String, CodingKey {
            case workflowList
            case glossaryList
            case replacementList
            case providerProfiles
            case preferences
        }

        private enum PreferenceKeyProbe: String, CodingKey {
            case modifierTrigger
            case backgroundAudioMode
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            workflowList = try container.decode(RawWorkflowList.self, forKey: .workflowList)
            glossaryList = try container.decode(RawGlossaryList.self, forKey: .glossaryList)
            replacementList = try container.decode(RawReplacementList.self, forKey: .replacementList)
            providerProfiles = try container.decode(RawProviderProfileList.self, forKey: .providerProfiles)
            preferences = try container.decode(PortablePreferences.self, forKey: .preferences)
            let preferenceKeys = try container.nestedContainer(keyedBy: PreferenceKeyProbe.self, forKey: .preferences)
            hasModifierTriggerKey = preferenceKeys.contains(.modifierTrigger)
            hasBackgroundAudioModeKey = preferenceKeys.contains(.backgroundAudioMode)
        }
    }

    private struct RawWorkflowList: Decodable {
        let version: Int
        let workflows: [RawWorkflow]
        let appRouting: [String: UUID]
        let categoryRouting: [String: UUID]?
        let hasCategoryRoutingKey: Bool
        let websiteRouting: [String: UUID]?
        let hasWebsiteRoutingKey: Bool
        let activeWorkflowID: UUID

        private enum CodingKeys: String, CodingKey {
            case version
            case workflows
            case appRouting
            case categoryRouting
            case websiteRouting
            case activeWorkflowID
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            workflows = try container.decode([RawWorkflow].self, forKey: .workflows)
            appRouting = try container.decode([String: UUID].self, forKey: .appRouting)
            hasCategoryRoutingKey = container.contains(.categoryRouting)
            categoryRouting = try container.decodeIfPresent([String: UUID].self, forKey: .categoryRouting)
            hasWebsiteRoutingKey = container.contains(.websiteRouting)
            websiteRouting = try container.decodeIfPresent([String: UUID].self, forKey: .websiteRouting)
            activeWorkflowID = try container.decode(UUID.self, forKey: .activeWorkflowID)
        }
    }

    private struct RawWorkflow: Decodable {
        let id: UUID
        let name: String
        let kind: RawWorkflowKind
        let dictationLocaleID: String
        let translationProvider: String?
        let openAIProfileID: UUID?
        let input: String?
        let includeSelectionContext: Bool?
        let speechEngine: String?
        let corrections: [Correction]?
        let deliveryOverride: String?
        let backgroundAudio: String?
        let examples: [FewShotExample]?
        let hasExamplesKey: Bool

        private enum CodingKeys: String, CodingKey {
            case id
            case name
            case kind
            case dictationLocaleID
            case translationProvider
            case openAIProfileID
            case input
            case includeSelectionContext
            case speechEngine
            case corrections
            case deliveryOverride
            case backgroundAudio
            case examples
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            name = try container.decode(String.self, forKey: .name)
            kind = try container.decode(RawWorkflowKind.self, forKey: .kind)
            dictationLocaleID = try container.decode(String.self, forKey: .dictationLocaleID)
            translationProvider = try container.decodeIfPresent(String.self, forKey: .translationProvider)
            openAIProfileID = try container.decodeIfPresent(UUID.self, forKey: .openAIProfileID)
            input = try container.decodeIfPresent(String.self, forKey: .input)
            includeSelectionContext = try container.decodeIfPresent(Bool.self, forKey: .includeSelectionContext)
            speechEngine = try container.decodeIfPresent(String.self, forKey: .speechEngine)
            corrections = try container.decodeIfPresent([Correction].self, forKey: .corrections)
            deliveryOverride = try container.decodeIfPresent(String.self, forKey: .deliveryOverride)
            backgroundAudio = try container.decodeIfPresent(String.self, forKey: .backgroundAudio)
            hasExamplesKey = container.contains(.examples)
            examples = try container.decodeIfPresent([FewShotExample].self, forKey: .examples)
        }
    }

    private enum RawWorkflowKind: Decodable {
        case translation(targetLanguage: String, tonePreset: String, customToneText: String)
        case polish(intensity: String?, tonePreset: String, customToneText: String)
        case custom(instruction: String, enforceOutputContract: Bool)
        case transcribeOnly(cleanup: Bool, spokenSymbols: Bool?)

        private enum CodingKeys: String, CodingKey { case translation, polish, custom, transcribeOnly }
        private enum OptionKeys: String, CodingKey {
            case targetLanguage, intensity, tonePreset, customToneText, instruction, enforceOutputContract, cleanup, spokenSymbols
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.allKeys.count == 1, let key = container.allKeys.first else {
                throw ConfigurationCodecError.invalidDocument
            }
            let options = try container.nestedContainer(keyedBy: OptionKeys.self, forKey: key)
            switch key {
            case .translation:
                self = .translation(
                    targetLanguage: try options.decode(String.self, forKey: .targetLanguage),
                    tonePreset: try options.decode(String.self, forKey: .tonePreset),
                    customToneText: try options.decode(String.self, forKey: .customToneText)
                )
            case .polish:
                self = .polish(
                    intensity: try options.decodeIfPresent(String.self, forKey: .intensity),
                    tonePreset: try options.decode(String.self, forKey: .tonePreset),
                    customToneText: try options.decode(String.self, forKey: .customToneText)
                )
            case .custom:
                self = .custom(
                    instruction: try options.decode(String.self, forKey: .instruction),
                    enforceOutputContract: try options.decode(Bool.self, forKey: .enforceOutputContract)
                )
            case .transcribeOnly:
                self = .transcribeOnly(
                    cleanup: try options.decode(Bool.self, forKey: .cleanup),
                    spokenSymbols: try options.decodeIfPresent(Bool.self, forKey: .spokenSymbols)
                )
            }
        }
    }

    private struct RawGlossaryList: Decodable {
        let version: Int
        let terms: [GlossaryTerm]
    }

    private struct RawReplacementList: Decodable {
        let version: Int
        let replacements: [Correction]
    }

    private struct RawProviderProfileList: Decodable {
        let version: Int
        let profiles: [ProviderProfile]
    }
}
