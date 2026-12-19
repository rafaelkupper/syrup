import Foundation
import Testing
@testable import Syrup

@MainActor
struct HomeStatusTests {
    @Test
    func headlineMatchesHowTheShortcutWorks() {
        typealias Headline = HomeStatus.Headline
        #expect(HomeStatus.headline(phase: .idle, input: .voice, mode: .hold, hasShortcut: true) == Headline(before: "Hold", after: "and speak"))
        #expect(HomeStatus.headline(phase: .idle, input: .voice, mode: .toggle, hasShortcut: true) == Headline(before: "Press", after: "and speak"))
        #expect(HomeStatus.headline(phase: .idle, input: .voice, mode: .hybrid, hasShortcut: true) == Headline(before: "Tap or hold", after: "to speak"))
        #expect(HomeStatus.headline(phase: .idle, input: .selection, mode: .hold, hasShortcut: true) == Headline(before: "Select text, then press"))
        #expect(HomeStatus.headline(phase: .idle, input: .selection, mode: .hybrid, hasShortcut: true) == Headline(before: "Select text, then press"))
        #expect(HomeStatus.headline(phase: .recording, input: .voice, mode: .hold, hasShortcut: true) == Headline(before: "Listening. Release", after: "to finish"))
        #expect(HomeStatus.headline(phase: .recording, input: .voice, mode: .toggle, hasShortcut: true) == Headline(before: "Listening. Press", after: "to finish"))
        #expect(HomeStatus.headline(phase: .recording, input: .voice, mode: .hybrid, hasShortcut: true) == Headline(before: "Listening. Release", after: "to finish"))
        #expect(HomeStatus.headline(phase: .recording, input: .voice, mode: .hybrid, hasShortcut: true, isHybridLatched: false) == Headline(before: "Listening. Release", after: "to finish"))
        #expect(HomeStatus.headline(phase: .recording, input: .voice, mode: .hybrid, hasShortcut: true, isHybridLatched: true) == Headline(before: "Listening. Press", after: "to finish"))
        #expect(HomeStatus.headline(phase: .recording, input: .voice, mode: .hold, hasShortcut: true, latchedModifierTrigger: .rightCommand) == Headline(before: "Listening. Double-tap Right ⌘ to finish", showsShortcut: false))
        #expect(HomeStatus.headline(phase: .recording, input: .voice, mode: .hybrid, hasShortcut: true, latchedModifierTrigger: .rightOption) == Headline(before: "Listening. Double-tap Right ⌥ to finish", showsShortcut: false))
        #expect(HomeStatus.headline(phase: .idle, input: .voice, mode: .hold, hasShortcut: false) == Headline(before: "Set a shortcut to start dictating", showsShortcut: false))
        #expect(HomeStatus.headline(phase: .idle, input: .voice, mode: .hold, hasShortcut: false, modifierTrigger: .rightCommand) == Headline(before: "Hold or double-tap Right ⌘ to speak", showsShortcut: false))
        #expect(HomeStatus.headline(phase: .idle, input: .voice, mode: .hybrid, hasShortcut: false, modifierTrigger: .fn) == Headline(before: "Hold or double-tap Fn to speak", showsShortcut: false))
        #expect(HomeStatus.headline(phase: .idle, input: .voice, mode: .toggle, hasShortcut: false, modifierTrigger: .rightOption) == Headline(before: "Double-tap Right ⌥ to speak", showsShortcut: false))
        #expect(HomeStatus.headline(phase: .idle, input: .selection, mode: .hold, hasShortcut: false, modifierTrigger: .rightCommand) == Headline(before: "Set a shortcut to start dictating", showsShortcut: false))
        #expect(HomeStatus.headline(phase: .error("No speech"), input: .voice, mode: .hold, hasShortcut: true) == Headline(before: "No speech", showsShortcut: false))

        // Onboarding taste instructions.
        #expect(HomeStatus.tasteInstruction(input: .voice, mode: .hold, hasShortcut: true) == Headline(before: "Hold", after: "and say anything."))
        #expect(HomeStatus.tasteInstruction(input: .voice, mode: .toggle, hasShortcut: true) == Headline(before: "Press", after: "and say anything."))
        #expect(HomeStatus.tasteInstruction(input: .voice, mode: .hybrid, hasShortcut: true) == Headline(before: "Tap or hold", after: "to say anything."))
        #expect(HomeStatus.tasteInstruction(input: .selection, mode: .hybrid, hasShortcut: true) == Headline(before: "Select text, then press"))
        #expect(HomeStatus.tasteInstruction(input: .voice, mode: .hybrid, hasShortcut: false) == Headline(before: "Set a shortcut, then say anything.", showsShortcut: false))
    }

    @Test
    func outcomeSaysWhereTheResultGoes() {
        let translate = WorkflowKind.translation(targetLanguage: "English", tonePreset: .neutral, customToneText: "")
        #expect(HomeStatus.outcome(kind: translate, pastes: true) == "Syrup translates it and pastes it where your cursor is.")
        #expect(HomeStatus.outcome(kind: translate, pastes: false) == "Syrup translates it and copies it to the clipboard.")

        let polish = WorkflowKind.polish(intensity: .standard, tonePreset: .neutral, customToneText: "")
        #expect(HomeStatus.outcome(kind: polish, pastes: true) == "Syrup polishes it in the original language and pastes it where your cursor is.")
        #expect(HomeStatus.outcome(kind: polish, pastes: false) == "Syrup polishes it in the original language and copies it to the clipboard.")
    }

    @Test
    func processingLabelDistinguishesPolishFromOtherRuns() {
        #expect(HomeStatus.processingLabel(for: .polish(workflowName: "Polish", intensity: .standard, toneInstruction: "")) == "Polishing")
        #expect(HomeStatus.processingLabel(for: .translation(targetLanguage: "English", toneInstruction: "")) == "Translating")
        #expect(HomeStatus.processingLabel(for: .custom(workflowName: "Mail", instruction: "Draft")) == "Translating")
        #expect(HomeStatus.processingLabel(for: .revision(adjustment: "shorter", instruction: "Revise")) == "Translating")
        #expect(HomeStatus.processingLabel(for: .contextual(workflowName: "Polish", instruction: "Polish")) == "Translating")
        #expect(HomeStatus.processingLabel(for: nil) == "Translating")
    }

    @Test
    func polishWorkflowSummaryAndStyleMatchInputMode() {
        let localeName = TranscriberAssetManager.displayName(for: Locale(identifier: "en-US"))
        let voice = Workflow(
            id: UUID(), name: "Polish",
            kind: .polish(intensity: .standard, tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil
        )
        let voiceWithContext = Workflow(
            id: UUID(), name: "Polish Context",
            kind: .polish(intensity: .heavy, tonePreset: .concise, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil,
            input: .voice, includeSelectionContext: true
        )
        let selection = Workflow(
            id: UUID(), name: "Polish Selection",
            kind: .polish(intensity: .light, tonePreset: .friendly, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil,
            input: .selection
        )

        #expect(voice.summary == "Voice · \(localeName) · Polish · Standard · Neutral")
        #expect(voiceWithContext.summary == "Voice + selected text · Polish · Heavy · Concise")
        #expect(selection.summary == "Selected text · Polish · Light · Friendly")
        #expect(WorkflowStyle(voice.kind) == .polish)

        let translateVoice = Workflow(
            id: UUID(), name: "Translate",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil
        )
        let translateContext = Workflow(
            id: UUID(), name: "Translate Context",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil,
            input: .voice, includeSelectionContext: true
        )
        let translateSelection = Workflow(
            id: UUID(), name: "Translate Selection",
            kind: .translation(targetLanguage: "English", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil,
            input: .selection
        )
        #expect(translateVoice.summary == "Voice · \(localeName) → English")
        #expect(translateContext.summary == "Voice + selected text → English")
        #expect(translateSelection.summary == "Selected text → English")
    }

    @Test
    func missingAccessibilityOnlyMattersWhenPasting() {
        var inputs = HomeStatus.Inputs(accessibility: .notRequested)
        #expect(HomeStatus.attentionItems(inputs).isEmpty)
        inputs.autoPasteEnabled = true
        #expect(HomeStatus.attentionItems(inputs).map(\.action) == [.open(.privacy)])
    }

    @Test
    func missingAccessibilityFollowsPastesForAnyWorkflowAcrossCombinations() throws {
        let suite = testDomainName("HomePastesForAnyWorkflow")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let defaultFlow = Workflow(
            id: UUID(), name: "Default", kind: .custom(instruction: "D", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil, deliveryOverride: .inherit
        )
        let pasteFlow = Workflow(
            id: UUID(), name: "Paste", kind: .custom(instruction: "P", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil, deliveryOverride: .paste
        )
        let copyFlow = Workflow(
            id: UUID(), name: "Copy", kind: .custom(instruction: "C", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil, deliveryOverride: .copyOnly
        )

        func items(accessibility: PermissionStatusModel.Status = .notRequested) -> [HomeStatus.AttentionItem] {
            HomeStatus.attentionItems(HomeStatus.Inputs(
                accessibility: accessibility,
                autoPasteEnabled: settings.pastesForAnyWorkflow
            ))
        }

        // Global off, all Default -> no warning
        settings.autoPasteEnabled = false
        settings.workflowList = WorkflowList(workflows: [defaultFlow])
        #expect(items().isEmpty)

        // Global off, inactive Paste -> warning appears
        settings.workflowList = WorkflowList(workflows: [defaultFlow, pasteFlow], activeWorkflowID: defaultFlow.id)
        #expect(items() == [HomeStatus.AttentionItem(
            message: "Pasting is off until Accessibility is allowed",
            severity: .warning,
            action: .open(.privacy)
        )])
        #expect(items(accessibility: .granted).isEmpty)

        // Global on, all Copy only -> no warning
        settings.autoPasteEnabled = true
        settings.workflowList = WorkflowList(workflows: [copyFlow])
        #expect(items().isEmpty)

        // Global on, active Copy only + inactive Default -> warning appears
        settings.workflowList = WorkflowList(workflows: [copyFlow, defaultFlow], activeWorkflowID: copyFlow.id)
        #expect(items().map(\.action) == [.open(.privacy)])
    }

    @Test
    func voicePermissionsAndLanguageDoNotMatterForSelectionWorkflows() {
        var inputs = HomeStatus.Inputs(
            microphone: .denied,
            speech: .denied,
            localeState: .failed("Portuguese"),
            localeMessage: "Portuguese language model could not be installed",
            speechModelName: "Parakeet Ultra"
        )
        #expect(HomeStatus.attentionItems(inputs).count == 4)
        inputs.usesVoice = false
        #expect(HomeStatus.attentionItems(inputs).isEmpty)
    }

    @Test
    func onlyWarningsChangeTheStatus() {
        let info = HomeStatus.AttentionItem(message: "1 suggestion", severity: .info, action: .open(.glossary))
        let warning = HomeStatus.AttentionItem(message: "Set up", severity: .warning, action: .open(.models))
        #expect(HomeStatus.status(phase: .idle, items: [info]).text == "Ready")
        #expect(HomeStatus.status(phase: .idle, items: [info, warning]).text == "Needs attention")
        #expect(HomeStatus.status(phase: .recording, items: [warning]).text == "Recording")
    }

    @Test
    func suggestionCountReadsNaturally() {
        let one = HomeStatus.attentionItems(HomeStatus.Inputs(glossarySuggestionCount: 1))
        let two = HomeStatus.attentionItems(HomeStatus.Inputs(glossarySuggestionCount: 2))
        #expect(one.map(\.message) == ["1 glossary suggestion is ready to review"])
        #expect(two.map(\.message) == ["2 glossary suggestions are ready to review"])
    }

    @Test
    func destinationNamesWhereTextGoes() {
        #expect(HomeStatus.destination(provider: .appleOnDevice, baseURL: "https://api.openai.com/v1") == nil)
        #expect(HomeStatus.destination(provider: .openAICompatible, baseURL: "https://api.openai.com/v1") == "api.openai.com")
        #expect(HomeStatus.destination(provider: .openAICompatible, baseURL: "http://localhost:11434/v1") == "localhost")
        #expect(HomeStatus.destination(provider: .openAICompatible, baseURL: "") == "Your OpenAI-compatible endpoint")
    }

    /// A Debug build's development environment can send runs elsewhere than the saved endpoint.
    @Test
    func destinationNamesADevelopmentOverrideRunsActuallyUse() {
        let local = "http://localhost:11434/v1"
        #expect(HomeStatus.destination(provider: .openAICompatible, baseURL: local, resolvedHost: "localhost") == "localhost")
        #expect(HomeStatus.destination(provider: .openAICompatible, baseURL: local, resolvedHost: nil) == "localhost")
        #expect(HomeStatus.destination(provider: .openAICompatible, baseURL: local, resolvedHost: "api.example.com")
            == "api.example.com (development override)")
        #expect(HomeStatus.destination(provider: .appleOnDevice, baseURL: local, resolvedHost: "api.example.com") == nil)
        // Runs trim the saved URL, so a stray space is not an override.
        #expect(HomeStatus.destination(provider: .openAICompatible, baseURL: " " + local + "\n", resolvedHost: "localhost") == "localhost")
    }

    @Test
    func destinationFootnoteComparesFullRouteAndShowsOnlyHostsForNamedProfiles() {
        let groq = ProviderProfile(
            name: "Groq Fast",
            baseURL: "https://api.groq.com:8443/openai/v1/secret-path",
            modelName: "llama-3.3-70b-versatile"
        )
        let profiles = ProviderProfileList(profiles: [groq])
        let translate = WorkflowKind.translation(targetLanguage: "English", tonePreset: .neutral, customToneText: "")

        let inheritWorkflow = Workflow(
            id: UUID(), name: "Inherit", kind: translate, dictationLocaleID: "en-US", translationProvider: nil
        )
        let sameDefaultWorkflow = Workflow(
            id: UUID(), name: "Same Default", kind: translate, dictationLocaleID: "en-US",
            translationProvider: .openAICompatible, openAIProfileID: nil
        )
        let transcribeWorkflow = Workflow(
            id: UUID(), name: "Transcribe", kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )
        #expect(
            HomeStatus.destinationFootnote(
                defaultProvider: .openAICompatible,
                workflows: [inheritWorkflow, sameDefaultWorkflow, transcribeWorkflow],
                providerProfiles: profiles
            ) == "Shows your default provider, which every workflow uses."
        )

        let profiledWorkflow = Workflow(
            id: UUID(), name: "Fast", kind: translate, dictationLocaleID: "en-US",
            translationProvider: .openAICompatible, openAIProfileID: groq.id
        )
        let appleWorkflow = Workflow(
            id: UUID(), name: "Private", kind: translate, dictationLocaleID: "en-US",
            translationProvider: .appleOnDevice
        )
        let missingWorkflow = Workflow(
            id: UUID(), name: "Broken", kind: translate, dictationLocaleID: "en-US",
            translationProvider: .openAICompatible, openAIProfileID: UUID()
        )
        let footnote = HomeStatus.destinationFootnote(
            defaultProvider: .openAICompatible,
            workflows: [inheritWorkflow, profiledWorkflow, appleWorkflow, missingWorkflow],
            providerProfiles: profiles
        )
        #expect(footnote.contains("Fast uses Groq Fast (api.groq.com)"))
        #expect(footnote.contains("Private uses Apple On-Device"))
        #expect(footnote.contains("Broken uses an unavailable provider profile"))
        #expect(footnote.contains("secret-path") == false)
        #expect(footnote.contains("https://") == false)
    }

    @Test
    func navigationOpensAWorkflowAndKeepsItAcrossTabs() {
        let navigation = SettingsNavigation()
        #expect(navigation.selectedTab == .home)
        #expect(navigation.selectedWorkflowID == nil)
        let id = UUID()
        navigation.openWorkflow(id)
        #expect(navigation.selectedTab == .workflows)
        #expect(navigation.selectedWorkflowID == id)
        navigation.selectedTab = .glossary
        navigation.selectedTab = .workflows
        #expect(navigation.selectedWorkflowID == id)
    }

    @Test
    func providerSetupProblemsOpenModels() {
        let items = HomeStatus.attentionItems(HomeStatus.Inputs(providerSetupMessage: "Finish setting up"))
        #expect(items.map(\.action) == [.open(.models)])
    }

    @Test
    func recentColorsFollowWhatTheRunDid() {
        func record(_ transformation: DictationRecord.TransformationSnapshot, provider: TranslationProvider? = .openAICompatible) -> DictationRecord {
            DictationRecord(
                id: UUID(), finishedAt: .now, transcript: "oi", output: "hi",
                transformation: transformation, outcome: .success, provider: provider, duration: 1
            )
        }
        #expect(WorkflowStyle(record(.translation(targetLanguage: "English", toneInstruction: ""))) == .translate)
        #expect(WorkflowStyle(record(.polish(workflowName: "Polish", intensity: .standard, toneInstruction: ""))) == .polish)
        #expect(WorkflowStyle.polish.color == .pink)
        #expect(WorkflowStyle.polish.systemImage == "pencil.line")
        #expect(WorkflowStyle(record(.custom(workflowName: "Polish", instruction: "Fix it"))) == .custom)
        #expect(WorkflowStyle(record(.contextual(workflowName: "Summarize", instruction: "Summarize"))) == .custom)
        #expect(WorkflowStyle(record(.contextual(workflowName: "Transcribe", instruction: ""), provider: nil)) == .transcribe)
        #expect(WorkflowStyle(DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "oi", output: "hi",
            transformation: .contextual(workflowName: "Future", instruction: ""),
            outcome: .success, provider: nil, isTranscribeOnly: false
        )) == .custom)
        #expect(WorkflowStyle(record(.revision(adjustment: "shorter", instruction: "Make it shorter"))) == .revise)
    }

    @Test
    func recentDetailSaysWhereTheResultCameFrom() {
        let transcribed = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "oi", output: "oi",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .success, provider: nil, duration: 0.6
        )
        #expect(HomeSettingsPane.recentDetail(transcribed).contains("on this Mac"))
        #expect(HomeSettingsPane.recentDetail(transcribed).hasSuffix(HomeStatus.durationLabel(0.6)))

        let unknownProvider = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "oi", output: "hi",
            transformation: .translation(targetLanguage: "English", toneInstruction: ""),
            outcome: .success, provider: nil, duration: 0.6
        )
        #expect(HomeSettingsPane.recentDetail(unknownProvider).contains("on this Mac") == false)
    }

    @Test
    func historyFromOlderBuildsDecodesWithoutADuration() throws {
        let record = DictationRecord(
            id: UUID(), finishedAt: .now, transcript: "oi", output: "hi",
            transformation: .contextual(workflowName: "Transcribe", instruction: ""),
            outcome: .success, duration: 0.9
        )
        let encoded = try JSONEncoder().encode(record)
        #expect(try JSONDecoder().decode(DictationRecord.self, from: encoded).duration == 0.9)

        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["duration"] = nil
        let older = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(DictationRecord.self, from: older).duration == nil)
    }
}

@MainActor
struct OnboardingLogicTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = testDomainName("SyrupOnboardingTests")
        return (try #require(TestDefaults(suiteName: suite)), suite)
    }

    @Test
    func aFreshInstallStaysPendingUntilDone() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(OnboardingGate.resolve(defaults))
        #expect(OnboardingGate.isPending(defaults))

        // Quitting midway shows it again, even though creating AppSettings has now written defaults.
        defaults.set("pt-BR", forKey: "dictationLocaleID")
        #expect(OnboardingGate.resolve(defaults))

        OnboardingGate.markDone(defaults)
        #expect(OnboardingGate.resolve(defaults) == false)
        #expect(OnboardingGate.isPending(defaults) == false)
    }

    @Test(arguments: ["workflowListV3", "workflowListV1", "dictationLocaleID", "targetLanguage"])
    func anyExistingSetupSkipsIt(key: String) throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("x", forKey: key)
        #expect(OnboardingGate.resolve(defaults) == false)
        #expect(OnboardingGate.isPending(defaults) == false)
    }

    @Test
    func creatingSettingsCountsAsExistingForTheNextDecision() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        _ = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(OnboardingGate.resolve(defaults) == false)
    }

    @Test
    func transcribeSkipsFlavor() {
        let translate = WorkflowKind.translation(targetLanguage: "English", tonePreset: .neutral, customToneText: "")
        #expect(OnboardingStep.steps(for: translate).contains(.flavor))
        #expect(OnboardingStep.steps(for: .transcribeOnly(cleanup: true)).contains(.flavor) == false)
    }

    @Test
    func theRecipeSwitchesBetweenTranslateAndTranscribe() {
        var workflow = Workflow(
            id: UUID(),
            name: "Translate",
            kind: .translation(targetLanguage: "Spanish", tonePreset: .friendly, customToneText: ""),
            dictationLocaleID: "pt-BR",
            translationProvider: nil
        )
        OnboardingRecipe.apply(.language("German"), to: &workflow)
        #expect(workflow.kind == .translation(targetLanguage: "German", tonePreset: .friendly, customToneText: ""))

        OnboardingRecipe.apply(.sameLanguage, to: &workflow)
        #expect(workflow.kind == .transcribeOnly(cleanup: true))
        #expect(workflow.name == "Transcribe")

        OnboardingRecipe.apply(.language("French"), to: &workflow)
        #expect(workflow.kind == .translation(targetLanguage: "French", tonePreset: .neutral, customToneText: ""))
        #expect(workflow.name == "Translate")
    }

    @Test
    func aRenamedWorkflowKeepsItsName() {
        var workflow = Workflow(
            id: UUID(),
            name: "My words",
            kind: .translation(targetLanguage: "Spanish", tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "pt-BR",
            translationProvider: nil
        )
        OnboardingRecipe.apply(.sameLanguage, to: &workflow)
        #expect(workflow.name == "My words")
    }

    @Test
    func customWorkflowsHaveNoTargetToChange() {
        #expect(OnboardingRecipe.target(of: .custom(instruction: "x", enforceOutputContract: true)) == nil)
        let polish = WorkflowKind.polish(intensity: .standard, tonePreset: .neutral, customToneText: "")
        #expect(OnboardingRecipe.target(of: polish) == nil)
        #expect(OnboardingStep.steps(for: polish).contains(.flavor))
    }

    @Test
    func theDictationLanguageComesFromThisMac() {
        let supported = [
            DictationLocaleOption(id: "en-US", displayName: "English"),
            DictationLocaleOption(id: "pt-BR", displayName: "Portuguese (Brazil)"),
            DictationLocaleOption(id: "pt-PT", displayName: "Portuguese (Portugal)"),
        ]
        #expect(OnboardingRecipe.preferredLocale(current: Locale(identifier: "pt_PT"), supported: supported) == "pt-PT")
        #expect(OnboardingRecipe.preferredLocale(current: Locale(identifier: "en_GB"), supported: supported) == "en-US")
        #expect(OnboardingRecipe.preferredLocale(current: Locale(identifier: "ja_JP"), supported: supported) == nil)

        let englishFirstAlphabetically = [DictationLocaleOption(id: "en-AU", displayName: "English (Australia)")] + supported
        #expect(OnboardingRecipe.preferredLocale(current: Locale(identifier: "en_BR"), supported: englishFirstAlphabetically) == "en-US")
    }

    @Test
    func anEnglishSpeakerStartsWithoutTranslatingToEnglish() {
        #expect(OnboardingRecipe.defaultTarget(dictationLocaleID: "en-US", fallback: "English") == .sameLanguage)
        #expect(OnboardingRecipe.defaultTarget(dictationLocaleID: "pt-BR", fallback: "English") == .language("English"))
        #expect(OnboardingRecipe.defaultTarget(dictationLocaleID: "en-US", fallback: "Spanish") == .language("Spanish"))
    }
}
