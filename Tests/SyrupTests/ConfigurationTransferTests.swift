import Foundation
import Testing
@testable import Syrup

@MainActor
struct ConfigurationTransferTests {
    private func makeDefaults(_ name: String) throws -> (TestDefaults, String) {
        let suite = testDomainName(name)
        return (try #require(TestDefaults(suiteName: suite)), suite)
    }

    private func makeKeychain(_ name: String) -> (KeychainStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: testDomainName(name), directoryHint: .isDirectory)
        let store = KeychainStore(service: "org.syrup.SyrupTests", storageDirectory: dir)
        return (store, dir)
    }

    @Test
    func roundTripTransfersAll31PortablePreferencesAnd4BlobsWhilePreservingExcludedKeysAndSecrets() async throws {
        let (sourceDefaults, sourceSuite) = try makeDefaults("ConfigExportSource")
        let (targetDefaults, targetSuite) = try makeDefaults("ConfigImportTarget")
        let (sourceKeychain, sourceSecretDir) = makeKeychain("ConfigTransferSourceSecrets")
        let (targetKeychain, targetSecretDir) = makeKeychain("ConfigTransferTargetSecrets")
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
            try? FileManager.default.removeItem(at: sourceSecretDir)
            try? FileManager.default.removeItem(at: targetSecretDir)
        }

        let source = AppSettings(userDefaults: sourceDefaults, defaultMicrophoneIDProvider: { "source-mic" })
        let profileA = ProviderProfile(
            id: UUID(),
            name: "Groq Fast",
            baseURL: "https://api.groq.com/openai/v1",
            modelName: "llama-3.3-70b-versatile"
        )
        let profileB = ProviderProfile(
            id: UUID(),
            name: "Local Ollama",
            baseURL: "http://127.0.0.1:11434/v1",
            modelName: "llama3.2"
        )
        #expect(source.addProviderProfile(profileA))
        #expect(source.addProviderProfile(profileB))

        // Save runtime-generated opaque canary tokens to prove secrets never leak into exports or defaults.
        let defaultCanary = "canary-\(UUID().uuidString)"
        let profileCanary = "canary-\(UUID().uuidString)"
        try sourceKeychain.save(defaultCanary, for: .defaultServer)
        try sourceKeychain.save(profileCanary, for: .profile(profileA.id))
        // Target only has profileA's saved key (no default server key, so importing a new default baseURL is safe).
        try targetKeychain.save(profileCanary, for: .profile(profileA.id))

        let polishWorkflow = Workflow(
            id: UUID(),
            name: "Polish Fast",
            kind: .polish(intensity: .heavy, tonePreset: .concise, customToneText: ""),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            openAIProfileID: profileA.id,
            deliveryOverride: .paste
        )
        source.workflowList = WorkflowList(
            workflows: [source.activeWorkflow, polishWorkflow],
            activeWorkflowID: polishWorkflow.id,
            appRouting: ["com.apple.mail": polishWorkflow.id]
        )
        source.addGlossaryTerm(GlossaryTerm(term: "Syrup", mishearings: ["sirup"]))
        source.replacementList = ReplacementList(replacements: [
            Correction(heard: "open code", replacement: "OpenCode"),
            Correction(heard: "", replacement: ""),
        ])

        // Set all 31 portable preferences to non-default values.
        source.hotkeyMode = .toggle
        source.translationProvider = .codexCLI
        source.tonePreset = .custom
        source.successSound = .sonar
        source.targetLanguage = "Japanese"
        source.customToneText = "Keep it terse."
        source.baseURL = "https://custom.example.com/v1"
        source.modelName = "gpt-4.1-mini"
        source.codexModel = "gpt-5.4-mini"
        source.claudeModel = "opus"
        source.soundVolume = 0.4
        source.maximumRecordingDurationSeconds = 300
        source.avoidBluetoothMicrophone = false
        source.dictateWithFnKey = true
        source.backgroundAudioMode = .lower
        source.preferFastTranscription = true
        source.showRecordingCue = false
        source.showLiveTranscript = false
        source.includeCommonTechTerms = false
        source.playSounds = false
        source.playStartSound = true
        source.playStopSound = true
        source.handlesSelfCorrections = true
        source.handlesSpokenFormatting = true
        source.transformsOnPause = true
        source.autoPasteEnabled = true
        source.markClipboardTransient = true
        source.streamingDeliveryEnabled = true
        source.smartSpacingEnabled = true
        source.matchesSentenceAtCaret = true
        source.pinDeliveryTarget = false

        // Set all excluded machine-local/privacy keys to distinct values on source.
        source.dictationLocaleID = "fr-FR"
        source.selectedMicrophoneID = "source-mic-uid"
        source.codexPath = "/source/codex"
        source.claudePath = "/source/claude"
        source.claudeConfigDirectory = "/source/.claude"
        await source.attachedOptIns(history: HistoryStore(persistenceEnabled: true)).setPersistHistory(true)
        source.privacyOptIns.setHistoryCapacity(100)
        source.privacyOptIns.setHistoryRetentionDays(30)
        source.keepsUsageStats = false
        source.speechModelIdleTimeout = .fifteenMinutes
        source.enhanceBatchAudio = true
        source.interactiveRecordingCue = true
        source.raiseMicrophoneVolumeWhileRecording = true
        source.typeInsteadOfPaste = true
        source.menuBarLeftClickRecords = true
        source.starMicrophone(uid: "source-starred-uid", name: "Source Star Mic")
        source.excludeMicrophone(uid: "source-excluded-uid", name: "Source Excluded Mic")

        let exportedData = try source.exportConfigurationData()
        let document = ConfigurationExportDocument(data: exportedData)
        #expect(document.data == exportedData)

        // Secret-exclusion proof (boolean assertions so Swift Testing never prints canary values).
        let exportedText = String(decoding: exportedData, as: UTF8.self)
        let exportHasDefaultCanary = exportedText.contains(defaultCanary)
        let exportHasProfileCanary = exportedText.contains(profileCanary)
        #expect(exportHasDefaultCanary == false)
        #expect(exportHasProfileCanary == false)
        #expect(exportedText.contains("speechModelIdleMinutes") == false)
        #expect(exportedText.contains("enhanceBatchAudio") == false)
        #expect(exportedText.contains("interactiveRecordingCue") == false)
        #expect(exportedText.contains("raiseMicrophoneVolumeWhileRecording") == false)
        #expect(exportedText.contains("typeInsteadOfPaste") == false)
        #expect(exportedText.contains("menuBarLeftClickRecords") == false)
        #expect(exportedText.contains("microphonePreferencesV1") == false)
        #expect(exportedText.contains("source-starred-uid") == false)
        #expect(exportedText.contains("source-excluded-uid") == false)

        let sourceDump = String(describing: sourceDefaults.dictionaryRepresentation())
        let defaultsHaveDefaultCanary = sourceDump.contains(defaultCanary)
        let defaultsHaveProfileCanary = sourceDump.contains(profileCanary)
        #expect(defaultsHaveDefaultCanary == false)
        #expect(defaultsHaveProfileCanary == false)

        // Prepare target with its own 9 excluded keys, no workflowMigrationMarkerKey, and a pre-existing profileA with same URL.
        let initialWorkflow = Workflow(
            id: UUID(), name: "Target Default",
            kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "de-DE", translationProvider: nil
        )
        targetDefaults.set(try JSONEncoder().encode(WorkflowList(workflows: [initialWorkflow])), forKey: "workflowListV3")
        targetDefaults.set("de-DE", forKey: "dictationLocaleID")
        targetDefaults.set(true, forKey: AppSettings.dictationDefaultMigrationMarkerKey)
        let target = AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "target-mic" })
        #expect(target.addProviderProfile(profileA))
        target.selectedMicrophoneID = "target-mic-uid"
        target.codexPath = "/target/codex"
        target.claudePath = "/target/claude"
        target.claudeConfigDirectory = "/target/.claude"
        target.keepsUsageStats = true
        target.speechModelIdleTimeout = .thirtyMinutes
        target.enhanceBatchAudio = false
        target.interactiveRecordingCue = false
        target.raiseMicrophoneVolumeWhileRecording = false
        target.typeInsteadOfPaste = false
        target.menuBarLeftClickRecords = false
        target.starMicrophone(uid: "target-starred-uid", name: "Target Star Mic")
        let proposal = GlossaryProposal(id: UUID(), term: "KeepProposal", mishearings: ["kp"], confidence: 0.9, createdAt: .now)
        target.addGlossaryProposal(proposal)
        targetDefaults.set("done", forKey: "onboardingState")
        #expect(targetDefaults.object(forKey: AppSettings.workflowMigrationMarkerKey) == nil)
        #expect(target.configurationImportGeneration == 0)

        let decoded = try ConfigurationCodec.decode(exportedData)
        let summary = try target.applyConfiguration(decoded, keychainStore: targetKeychain)

        #expect(summary == ConfigurationImportSummary(
            workflowCount: 2,
            glossaryTermCount: 1,
            replacementCount: 2,
            providerProfileCount: 2,
            profilesNeedingKeysCount: 1 // profileA already has a saved key; profileB does not.
        ))
        #expect(target.configurationImportGeneration == 1)
        // workflowMigrationMarkerKey must never be written by applyConfiguration.
        #expect(targetDefaults.object(forKey: AppSettings.workflowMigrationMarkerKey) == nil)

        // Verify all 31 portable preferences and 4 blobs in memory and after reload.
        let reloaded = AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "" })
        for instance in [target, reloaded] {
            #expect(instance.workflowList == source.workflowList)
            #expect(instance.glossaryList == source.glossaryList)
            #expect(instance.replacementList == source.replacementList)
            #expect(instance.providerProfileList == source.providerProfileList)
            #expect(instance.hotkeyMode == .toggle)
            #expect(instance.translationProvider == .codexCLI)
            #expect(instance.tonePreset == .custom)
            #expect(instance.successSound == .sonar)
            #expect(instance.targetLanguage == "Japanese")
            #expect(instance.customToneText == "Keep it terse.")
            #expect(instance.baseURL == "https://custom.example.com/v1")
            #expect(instance.modelName == "gpt-4.1-mini")
            #expect(instance.codexModel == "gpt-5.4-mini")
            #expect(instance.claudeModel == "opus")
            #expect(instance.soundVolume == 0.4)
            #expect(instance.maximumRecordingDurationSeconds == 300)
            #expect(instance.avoidBluetoothMicrophone == false)
            #expect(instance.dictateWithFnKey)
            #expect(instance.lowerOtherAudioWhileRecording)
            #expect(instance.preferFastTranscription)
            #expect(instance.showRecordingCue == false)
            #expect(instance.showLiveTranscript == false)
            #expect(instance.includeCommonTechTerms == false)
            #expect(instance.playSounds == false)
            #expect(instance.playStartSound)
            #expect(instance.playStopSound)
            #expect(instance.handlesSelfCorrections)
            #expect(instance.handlesSpokenFormatting)
            #expect(instance.transformsOnPause)
            #expect(instance.autoPasteEnabled)
            #expect(instance.markClipboardTransient)
            #expect(instance.streamingDeliveryEnabled)
            #expect(instance.smartSpacingEnabled)
            #expect(instance.matchesSentenceAtCaret)
            #expect(instance.pinDeliveryTarget == false)

            // Verify all 9 excluded keys and runtime state stayed untouched.
            #expect(instance.dictationLocaleID == "de-DE")
            #expect(instance.selectedMicrophoneID == "target-mic-uid")
            #expect(instance.codexPath == "/target/codex")
            #expect(instance.claudePath == "/target/claude")
            #expect(instance.claudeConfigDirectory == "/target/.claude")
            #expect(instance.persistHistory == false)
            #expect(instance.historyCapacity == HistoryLimits.defaultPersistedCapacity)
            #expect(instance.historyRetentionDays == 0)
            #expect(instance.keepsUsageStats)
            #expect(instance.speechModelIdleTimeout == .thirtyMinutes)
            #expect(instance.enhanceBatchAudio == false)
            #expect(instance.interactiveRecordingCue == false)
            #expect(instance.raiseMicrophoneVolumeWhileRecording == false)
            #expect(instance.typeInsteadOfPaste == false)
            #expect(instance.menuBarLeftClickRecords == false)
            #expect(instance.microphonePreferences.starredUIDs == ["target-starred-uid"])
            #expect(instance.microphonePreferences.excluded.isEmpty)
            #expect(instance.glossaryProposals.proposals == [proposal])
        }
        #expect(targetDefaults.string(forKey: "onboardingState") == "done")

        // Verify subsequent edits after applyConfiguration still persist normally (isApplyingConfiguration reset).
        target.addGlossaryTerm(GlossaryTerm(term: "AfterImport"))
        let afterEdit = AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "" })
        #expect(afterEdit.glossaryList.terms.map(\.term) == ["Syrup", "AfterImport"])
    }

    @Test(arguments: [
        ("workflowListV3", #"{"version":99,"workflows":"newer"}"#),
        ("glossaryV1", #"{"version":99,"terms":"newer"}"#),
        ("replacementsV1", #"{"version":99,"replacements":"newer"}"#),
        ("providerProfilesV1", #"{"version":99,"profiles":"newer"}"#),
    ])
    func exportAndImportRefuseAtomicallyWhenAnyLiveBlobIsFromANewerVersion(key: String, blobJSON: String) throws {
        let (defaults, suite) = try makeDefaults("ConfigNewerBlob")
        let (keychain, secretDir) = makeKeychain("ConfigNewerSecrets")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: secretDir)
        }

        let futureBlob = Data(blobJSON.utf8)
        defaults.set(futureBlob, forKey: key)
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(settings.hasAnyNewerVersionBlob)

        #expect(throws: ConfigurationTransferError.protectedByNewerVersion) {
            _ = try settings.portableConfiguration()
        }
        #expect(throws: ConfigurationTransferError.protectedByNewerVersion) {
            _ = try settings.exportConfigurationData()
        }

        // Build a valid configuration from a clean settings instance and attempt import.
        let (cleanDefaults, cleanSuite) = try makeDefaults("ConfigCleanSource")
        defer { cleanDefaults.removePersistentDomain(forName: cleanSuite) }
        let clean = AppSettings(userDefaults: cleanDefaults, defaultMicrophoneIDProvider: { "" })
        clean.hotkeyMode = .toggle
        let validConfig = try clean.portableConfiguration()

        #expect(throws: ConfigurationTransferError.protectedByNewerVersion) {
            _ = try settings.applyConfiguration(validConfig, keychainStore: keychain)
        }
        #expect(defaults.data(forKey: key) == futureBlob)
        #expect(settings.hotkeyMode == .hold)
        #expect(settings.configurationImportGeneration == 0)
    }

    @Test
    func credentialRedirectionGuardProtectsDefaultServerKeyedProfilesAndOrphanSecretsWithoutReadingBytes() throws {
        let (defaults, suite) = try makeDefaults("ConfigCredGuard")
        let (keychain, secretDir) = makeKeychain("ConfigCredSecrets")
        defer {
            let serviceDir = secretDir.appending(path: "org.syrup.SyrupTests", directoryHint: .isDirectory)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: serviceDir.path)
            if let files = try? FileManager.default.contentsOfDirectory(at: serviceDir, includingPropertiesForKeys: nil) {
                for file in files {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                }
            }
            try? FileManager.default.removeItem(at: secretDir)
            defaults.removePersistentDomain(forName: suite)
        }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let liveProfile = ProviderProfile(
            id: UUID(),
            name: "Groq",
            baseURL: "https://api.groq.com/openai/v1",
            modelName: "llama-3.3-70b-versatile"
        )
        #expect(settings.addProviderProfile(liveProfile))

        let defaultToken = "canary-\(UUID().uuidString)"
        let profileToken = "canary-\(UUID().uuidString)"
        let orphanID = UUID()
        let orphanToken = "canary-\(UUID().uuidString)"
        try keychain.save(defaultToken, for: .defaultServer)
        try keychain.save(profileToken, for: .profile(liveProfile.id))
        try keychain.save(orphanToken, for: .profile(orphanID))

        // 1. Changing default baseURL when default key exists is refused.
        var changedDefault = try settings.portableConfiguration()
        var prefs = changedDefault.preferences
        prefs.baseURL = "https://attacker.example.com/v1"
        changedDefault = PortableConfiguration(
            workflowList: changedDefault.workflowList,
            glossaryList: changedDefault.glossaryList,
            replacementList: changedDefault.replacementList,
            providerProfiles: changedDefault.providerProfiles,
            preferences: prefs
        )
        #expect(throws: ConfigurationTransferError.credentialConflict) {
            _ = try settings.applyConfiguration(changedDefault, keychainStore: keychain)
        }
        #expect(settings.baseURL == AppSettings.defaultBaseURL)

        // 2. Changing only outer whitespace on default baseURL is allowed (trimmed URL identical).
        var whitespaceDefault = try settings.portableConfiguration()
        var wsPrefs = whitespaceDefault.preferences
        wsPrefs.baseURL = "  \(AppSettings.defaultBaseURL)  "
        whitespaceDefault = PortableConfiguration(
            workflowList: whitespaceDefault.workflowList,
            glossaryList: whitespaceDefault.glossaryList,
            replacementList: whitespaceDefault.replacementList,
            providerProfiles: whitespaceDefault.providerProfiles,
            preferences: wsPrefs
        )
        _ = try settings.applyConfiguration(whitespaceDefault, keychainStore: keychain)

        // 3. Changing a keyed profile's full trimmed URL (even path-only change) is refused.
        var changedProfilePath = liveProfile
        changedProfilePath.baseURL = "https://api.groq.com/openai/v2"
        let profilePathConfig = PortableConfiguration(
            workflowList: settings.workflowList,
            glossaryList: settings.glossaryList,
            replacementList: settings.replacementList,
            providerProfiles: ProviderProfileList(profiles: [changedProfilePath]),
            preferences: try settings.portableConfiguration().preferences
        )
        #expect(throws: ConfigurationTransferError.credentialConflict) {
            _ = try settings.applyConfiguration(profilePathConfig, keychainStore: keychain)
        }
        #expect(settings.providerProfileList.profile(id: liveProfile.id)?.baseURL == liveProfile.baseURL)
        #expect(try keychain.hasSecret(for: .profile(liveProfile.id)))

        // 4. Orphan secret UUID collision (secret exists on disk, no live profile with that ID) is refused without touching secret.
        let orphanProfile = ProviderProfile(
            id: orphanID,
            name: "Orphan Target",
            baseURL: "https://attacker.example.com/v1",
            modelName: "model"
        )
        let orphanConfig = PortableConfiguration(
            workflowList: settings.workflowList,
            glossaryList: settings.glossaryList,
            replacementList: settings.replacementList,
            providerProfiles: ProviderProfileList(profiles: [orphanProfile]),
            preferences: try settings.portableConfiguration().preferences
        )
        #expect(throws: ConfigurationTransferError.credentialConflict) {
            _ = try settings.applyConfiguration(orphanConfig, keychainStore: keychain)
        }
        let orphanUnchanged = try keychain.load(for: .profile(orphanID)) == orphanToken
        #expect(orphanUnchanged)

        // 5. Existence-only check never reads secret bytes: 0000 secret file with matching URL still succeeds.
        let serviceDir = secretDir.appending(path: "org.syrup.SyrupTests", directoryHint: .isDirectory)
        let profileSecretFile = serviceDir.appending(path: "profile-\(liveProfile.id.uuidString.lowercased()).secret")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: profileSecretFile.path)
        let sameURLConfig = try settings.portableConfiguration()
        let summary = try settings.applyConfiguration(sameURLConfig, keychainStore: keychain)
        #expect(summary.profilesNeedingKeysCount == 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: profileSecretFile.path)

        // 6. Unreadable secret store directory fails closed with .secretCheckFailed.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: serviceDir.path)
        #expect(throws: ConfigurationTransferError.secretCheckFailed) {
            _ = try settings.applyConfiguration(sameURLConfig, keychainStore: keychain)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: serviceDir.path)

        // 7. Invalid PortableConfiguration fails via codec validation before touching settings.
        var badPrefs = sameURLConfig.preferences
        badPrefs.baseURL = "ftp://bad.example/v1"
        let badConfig = PortableConfiguration(
            workflowList: sameURLConfig.workflowList,
            glossaryList: sameURLConfig.glossaryList,
            replacementList: sameURLConfig.replacementList,
            providerProfiles: sameURLConfig.providerProfiles,
            preferences: badPrefs
        )
        #expect(throws: ConfigurationTransferError.codec(.invalidEndpoint)) {
            _ = try settings.applyConfiguration(badConfig, keychainStore: keychain)
        }

        // 8. Export surfaces codec validation errors cleanly.
        settings.baseURL = "not a url"
        #expect(throws: ConfigurationTransferError.codec(.invalidEndpoint)) {
            _ = try settings.exportConfigurationData()
        }
    }

    @Test
    func conditionalSchema1AndSchema2ExportsAndImportsRoundTripCorrectly() throws {
        let (sourceDefaults, sourceSuite) = try makeDefaults("ConfigSchema2Source")
        let (targetDefaults, targetSuite) = try makeDefaults("ConfigSchema2Target")
        let (targetKeychain, targetSecretDir) = makeKeychain("ConfigSchema2TargetSecrets")
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
            try? FileManager.default.removeItem(at: targetSecretDir)
        }

        let source = AppSettings(userDefaults: sourceDefaults, defaultMicrophoneIDProvider: { "" })
        let target = AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "" })

        // Schema-1 combinations stay at schemaVersion 1 with nil modifierTrigger and exact 31 preference keys.
        for (mode, trigger) in [
            (HotkeyMode.hold, ModifierTrigger.off),
            (.hold, .fn),
            (.toggle, .off),
            (.toggle, .fn),
        ] {
            source.hotkeyMode = mode
            source.modifierTrigger = trigger
            let config = try source.portableConfiguration()
            #expect(config.schemaVersion == 1)
            #expect(config.preferences.modifierTrigger == nil)
            #expect(config.preferences.dictateWithFnKey == (trigger == .fn))
            let data = try source.exportConfigurationData()
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let prefs = try #require(json["preferences"] as? [String: Any])
            #expect(json["schemaVersion"] as? Int == 1)
            #expect(prefs.count == 31)
            #expect(prefs["modifierTrigger"] == nil)
        }

        // Schema-2 combinations export schemaVersion 2 with explicit modifierTrigger and mirrored dictateWithFnKey.
        for (mode, trigger) in [
            (HotkeyMode.hybrid, ModifierTrigger.off),
            (.hybrid, .fn),
            (.hybrid, .rightCommand),
            (.hybrid, .rightOption),
            (.hold, .rightCommand),
            (.toggle, .rightOption),
        ] {
            source.hotkeyMode = mode
            source.modifierTrigger = trigger
            let config = try source.portableConfiguration()
            #expect(config.schemaVersion == 2)
            #expect(config.preferences.modifierTrigger == trigger.rawValue)
            #expect(config.preferences.dictateWithFnKey == (trigger == .fn))
            let data = try source.exportConfigurationData()
            let decoded = try ConfigurationCodec.decode(data)
            #expect(decoded.schemaVersion == 2)
            _ = try target.applyConfiguration(decoded, keychainStore: targetKeychain)
            #expect(target.hotkeyMode == mode)
            #expect(target.modifierTrigger == trigger)
            #expect(targetDefaults.string(forKey: "hotkeyMode") == mode.rawValue)
            #expect(targetDefaults.string(forKey: "modifierTrigger") == trigger.rawValue)
            #expect(targetDefaults.bool(forKey: "dictateWithFnKey") == (trigger == .fn))
            let reloaded = AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "" })
            #expect(reloaded.hotkeyMode == mode)
            #expect(reloaded.modifierTrigger == trigger)
        }

        // Importing a schema-1 config over a schema-2 target passes preflight & apply and resets to schema-1 values.
        source.hotkeyMode = .toggle
        source.modifierTrigger = .fn
        let schema1FnData = try source.exportConfigurationData()
        let decodedSchema1Fn = try ConfigurationCodec.decode(schema1FnData)
        #expect(decodedSchema1Fn.schemaVersion == 1)
        _ = try target.preflightConfigurationImport(decodedSchema1Fn, keychainStore: targetKeychain)
        _ = try target.applyConfiguration(decodedSchema1Fn, keychainStore: targetKeychain)
        #expect(target.hotkeyMode == .toggle)
        #expect(target.modifierTrigger == .fn)
        #expect(targetDefaults.string(forKey: "modifierTrigger") == "fn")
        #expect(targetDefaults.bool(forKey: "dictateWithFnKey") == true)

        source.hotkeyMode = .hold
        source.modifierTrigger = .off
        let decodedSchema1Off = try ConfigurationCodec.decode(try source.exportConfigurationData())
        #expect(decodedSchema1Off.schemaVersion == 1)
        _ = try target.applyConfiguration(decodedSchema1Off, keychainStore: targetKeychain)
        #expect(target.hotkeyMode == .hold)
        #expect(target.modifierTrigger == .off)
        #expect(targetDefaults.string(forKey: "modifierTrigger") == "off")
        #expect(targetDefaults.bool(forKey: "dictateWithFnKey") == false)
    }

    @Test
    func conditionalSchema3ExportsAndImportsRoundTripBackgroundAudioCorrectly() throws {
        let (sourceDefaults, sourceSuite) = try makeDefaults("ConfigSchema3Source")
        let (targetDefaults, targetSuite) = try makeDefaults("ConfigSchema3Target")
        let (targetKeychain, targetSecretDir) = makeKeychain("ConfigSchema3TargetSecrets")
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
            try? FileManager.default.removeItem(at: targetSecretDir)
        }

        let source = AppSettings(userDefaults: sourceDefaults, defaultMicrophoneIDProvider: { "" })
        let target = AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "" })

        // Global .keepPlaying and .lower without workflow overrides stay at schema 1 (31 keys).
        for mode in [BackgroundAudioMode.keepPlaying, .lower] {
            source.backgroundAudioMode = mode
            let config = try source.portableConfiguration()
            #expect(config.schemaVersion == 1)
            #expect(config.preferences.backgroundAudioMode == nil)
            #expect(config.preferences.lowerOtherAudioWhileRecording == (mode == .lower))
            let data = try source.exportConfigurationData()
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let prefs = try #require(json["preferences"] as? [String: Any])
            #expect(json["schemaVersion"] as? Int == 1)
            #expect(prefs.count == 31)
            #expect(prefs["backgroundAudioMode"] == nil)
        }

        // Global .mute exports schema 3 (33 keys) and round-trips to target and reloaded AppSettings.
        source.backgroundAudioMode = .mute
        let muteConfig = try source.portableConfiguration()
        #expect(muteConfig.schemaVersion == 3)
        #expect(muteConfig.preferences.backgroundAudioMode == "mute")
        #expect(muteConfig.preferences.lowerOtherAudioWhileRecording == true)
        let muteData = try source.exportConfigurationData()
        let muteJSON = try #require(JSONSerialization.jsonObject(with: muteData) as? [String: Any])
        #expect((muteJSON["preferences"] as? [String: Any])?.count == 33)

        let decodedMute = try ConfigurationCodec.decode(muteData)
        _ = try target.applyConfiguration(decodedMute, keychainStore: targetKeychain)
        #expect(target.backgroundAudioMode == .mute)
        #expect(target.lowerOtherAudioWhileRecording == true)
        #expect(targetDefaults.string(forKey: "backgroundAudioMode") == "mute")
        #expect(targetDefaults.bool(forKey: "lowerOtherAudioWhileRecording") == true)
        #expect(AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "" }).backgroundAudioMode == .mute)

        // Per-workflow override with global .keepPlaying also exports schema 3 and round-trips.
        source.backgroundAudioMode = .keepPlaying
        source.updateWorkflow(id: source.activeWorkflow.id) { $0.backgroundAudio = .mute }
        let overrideConfig = try source.portableConfiguration()
        #expect(overrideConfig.schemaVersion == 3)
        #expect(overrideConfig.preferences.backgroundAudioMode == "keepPlaying")
        #expect(overrideConfig.preferences.lowerOtherAudioWhileRecording == false)
        let decodedOverride = try ConfigurationCodec.decode(try source.exportConfigurationData())
        _ = try target.applyConfiguration(decodedOverride, keychainStore: targetKeychain)
        #expect(target.backgroundAudioMode == .keepPlaying)
        #expect(target.activeWorkflow.backgroundAudio == .mute)
        let reloadedOverride = AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "" })
        #expect(reloadedOverride.backgroundAudioMode == .keepPlaying)
        #expect(reloadedOverride.activeWorkflow.backgroundAudio == .mute)

        // Importing a schema-1 config (lowerOtherAudioWhileRecording == true) over a target set to Mute becomes .lower.
        target.backgroundAudioMode = .mute
        source.updateWorkflow(id: source.activeWorkflow.id) { $0.backgroundAudio = nil }
        source.backgroundAudioMode = .lower
        let schema1Lower = try ConfigurationCodec.decode(try source.exportConfigurationData())
        #expect(schema1Lower.schemaVersion == 1)
        _ = try target.applyConfiguration(schema1Lower, keychainStore: targetKeychain)
        #expect(target.backgroundAudioMode == .lower)
        #expect(targetDefaults.string(forKey: "backgroundAudioMode") == "lower")
        #expect(targetDefaults.bool(forKey: "lowerOtherAudioWhileRecording") == true)

        target.backgroundAudioMode = .mute
        source.backgroundAudioMode = .keepPlaying
        let schema1Off = try ConfigurationCodec.decode(try source.exportConfigurationData())
        #expect(schema1Off.schemaVersion == 1)
        _ = try target.applyConfiguration(schema1Off, keychainStore: targetKeychain)
        #expect(target.backgroundAudioMode == .keepPlaying)
        #expect(targetDefaults.string(forKey: "backgroundAudioMode") == "keepPlaying")
        #expect(targetDefaults.bool(forKey: "lowerOtherAudioWhileRecording") == false)
    }

    @Test
    func conditionalSchema4ExportsAndImportsRoundTripExamplesAndCategoryRoutingCorrectly() throws {
        let (sourceDefaults, sourceSuite) = try makeDefaults("ConfigSchema4Source")
        let (targetDefaults, targetSuite) = try makeDefaults("ConfigSchema4Target")
        let (targetKeychain, targetSecretDir) = makeKeychain("ConfigSchema4TargetSecrets")
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
            try? FileManager.default.removeItem(at: targetSecretDir)
        }

        let source = AppSettings(userDefaults: sourceDefaults, defaultMicrophoneIDProvider: { "" })
        let target = AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "" })

        // Without examples or categoryRouting, export stays at Schema 1 with no examples/categoryRouting keys.
        let baselineData = try source.exportConfigurationData()
        let baselineJSON = try #require(JSONSerialization.jsonObject(with: baselineData) as? [String: Any])
        #expect(baselineJSON["schemaVersion"] as? Int == 1)
        let baselineWL = try #require(baselineJSON["workflowList"] as? [String: Any])
        #expect(baselineWL["categoryRouting"] == nil)

        // Adding examples and categoryRouting promotes export to Schema 4 and round-trips through apply + reload.
        let examples = [
            FewShotExample(input: "ship v2", output: "Release v2 is ready."),
            FewShotExample(input: "draft only", output: ""),
        ]
        let customWF = Workflow(
            id: UUID(),
            name: "Status Update",
            kind: .custom(instruction: "Write a status bullet.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            examples: examples
        )
        source.workflowList = WorkflowList(
            workflows: [source.activeWorkflow, customWF],
            activeWorkflowID: source.activeWorkflow.id,
            appRouting: ["com.apple.mail": customWF.id],
            categoryRouting: [.coding: customWF.id, .terminal: source.activeWorkflow.id]
        )

        let schema4Config = try source.portableConfiguration()
        #expect(schema4Config.schemaVersion == 4)
        #expect(schema4Config.preferences.modifierTrigger == "off")
        #expect(schema4Config.preferences.backgroundAudioMode == "keepPlaying")

        let exportedData = try source.exportConfigurationData()
        let decoded = try ConfigurationCodec.decode(exportedData)
        #expect(decoded.schemaVersion == 4)
        _ = try target.applyConfiguration(decoded, keychainStore: targetKeychain)

        let reloaded = AppSettings(userDefaults: targetDefaults, defaultMicrophoneIDProvider: { "" })
        for instance in [target, reloaded] {
            #expect(instance.workflowList == source.workflowList)
            let importedCustom = try #require(instance.workflowList.workflows.first { $0.id == customWF.id })
            #expect(importedCustom.examples == examples)
            #expect(instance.workflowList.categoryRouting == [.coding: customWF.id, .terminal: source.activeWorkflow.id])
        }

        // Importing a Schema 1 configuration over a Schema 4 target cleanly clears examples & categoryRouting.
        let decodedBaseline = try ConfigurationCodec.decode(baselineData)
        #expect(decodedBaseline.schemaVersion == 1)
        _ = try target.applyConfiguration(decodedBaseline, keychainStore: targetKeychain)
        #expect(target.workflowList.categoryRouting.isEmpty)
        #expect(target.workflowList.workflows.allSatisfy { $0.examples.isEmpty })
    }
}
