import Foundation
import Testing
@testable import Syrup

@MainActor
struct EarlyTransformationNoteTests {
    private let translate = WorkflowKind.translation(targetLanguage: "English", tonePreset: .neutral, customToneText: "")

    private func workflow(
        _ name: String,
        provider: TranslationProvider? = nil,
        engine: SpeechEngine = .apple,
        input: WorkflowInput = .voice,
        kind: WorkflowKind? = nil
    ) -> Workflow {
        Workflow(
            id: UUID(),
            name: name,
            kind: kind ?? translate,
            dictationLocaleID: "pt-BR",
            translationProvider: provider,
            input: input,
            speechEngine: engine
        )
    }

    private let cue = "This feature only works with Apple On-Device models or a server on this Mac."
    private let cloudURL = "https://api.openai.com/v1"

    private func note(_ provider: TranslationProvider, _ baseURL: String, _ workflows: [Workflow]) -> EarlyTransformationNote {
        EarlyTransformationNote.make(provider: provider, baseURL: baseURL, workflows: workflows)
    }

    private func note(_ provider: TranslationProvider, _ workflows: [Workflow]) -> EarlyTransformationNote {
        note(provider, "", workflows)
    }

    @Test
    func providerDecidesWhetherTheToggleIsAvailable() {
        let plain = [workflow("Translate"), workflow("Polish")]
        let apple = note(.appleOnDevice, plain)
        #expect(apple == EarlyTransformationNote(isAvailable: true, message: "Works for all your voice workflows.", detail: nil))
        #expect(note(.appleOnDevice, [workflow("Translate")]).message == "Works for your voice workflow.")

        #expect(note(.openAICompatible, " http://localhost:11434/v1 ", plain).isAvailable)
        #expect(note(.openAICompatible, "http://127.0.0.1:1234/v1", plain).isAvailable)
        #expect(note(.openAICompatible, "http://[::1]:1234/v1", plain).isAvailable)

        // Off this Mac, or no usable address: disabled with the one cue and nothing else.
        for (provider, baseURL) in [
            (TranslationProvider.openAICompatible, cloudURL),
            (.openAICompatible, "http://192.0.2.20:11434/v1"),
            (.openAICompatible, ""),
            (.openAICompatible, "localhost:11434"),
            (.codexCLI, "http://localhost:11434/v1"),
        ] {
            #expect(note(provider, baseURL, plain) == EarlyTransformationNote(isAvailable: false, message: cue, detail: nil))
        }
    }

    @Test
    func transcribeAndSelectionWorkflowsAreNotCounted() {
        let ignored = [
            workflow("Translate"),
            workflow("Transcribe", kind: .transcribeOnly(cleanup: true)),
            workflow("Summarize Selection", input: .selection),
        ]
        #expect(note(.appleOnDevice, ignored) == EarlyTransformationNote(isAvailable: true, message: "Works for your voice workflow.", detail: nil))

        let none = Array(ignored.dropFirst())
        let unavailable = note(.appleOnDevice, none)
        #expect(unavailable.isAvailable == false)
        #expect(unavailable.message == cue)
        #expect(unavailable.detail == "It also needs a voice workflow other than Transcribe.")
        #expect(note(.appleOnDevice, []).isAvailable == false)
    }

    @Test
    func speechModelGetsASecondLineOnlyWhenItIsTheBlocker() {
        let parakeet = note(.appleOnDevice, [workflow("Notes", engine: .parakeetUltra)])
        #expect(parakeet == EarlyTransformationNote(
            isAvailable: false,
            message: cue,
            detail: "It also needs the Apple speech model. Notes uses Parakeet Ultra."
        ))
        #expect(parakeet.spokenReason == "\(cue) It also needs the Apple speech model. Notes uses Parakeet Ultra.")

        let two = note(.appleOnDevice, [workflow("A", engine: .parakeetUltra), workflow("B", engine: .nemotronStreaming)])
        #expect(two.detail == "It also needs the Apple speech model. 2 voice workflows use downloaded models.")

        // Cloud provider and a downloaded model: the provider is in the way, so the cue says it all.
        #expect(note(.openAICompatible, cloudURL, [workflow("Notes", engine: .parakeetUltra)]).detail == nil)
        // A downloaded model on a workflow that also picks Codex CLI: the provider still blocks it.
        #expect(note(.appleOnDevice, [workflow("Notes", provider: .codexCLI, engine: .parakeetUltra)]).detail == nil)

        // One blocked by speech, one by provider: only the speech one is named.
        let mixed = note(.appleOnDevice, [workflow("Notes", engine: .parakeetRedux), workflow("Cloud", provider: .codexCLI)])
        #expect(mixed.detail == "It also needs the Apple speech model. Notes uses Parakeet Redux.")
    }

    @Test
    func availableNoteNamesWhatItReachesAndSkips() {
        let mixed = [workflow("Translate"), workflow("Notes", engine: .parakeetUltra), workflow("Cloud", provider: .codexCLI)]
        #expect(note(.appleOnDevice, mixed) == EarlyTransformationNote(
            isAvailable: true,
            message: "Works for Translate.",
            detail: "Not for the other 2, which use a downloaded speech model or a provider that isn't on this Mac."
        ))

        #expect(note(.appleOnDevice, [workflow("Translate"), workflow("Polish"), workflow("Notes", engine: .parakeetRedux)])
            == EarlyTransformationNote(isAvailable: true, message: "Works for Translate and Polish.", detail: "Not for Notes, which uses Parakeet Redux."))

        // A workflow that picks Apple On-Device keeps the toggle usable with a cloud default.
        let override = note(.openAICompatible, cloudURL, [workflow("Translate"), workflow("Private", provider: .appleOnDevice)])
        #expect(override == EarlyTransformationNote(
            isAvailable: true,
            message: "Works for Private.",
            detail: "Not for Translate, which uses a provider that isn't on this Mac."
        ))
        #expect(note(.codexCLI, [workflow("Private", provider: .appleOnDevice)]).message == "Works for your voice workflow.")

        let both = note(.appleOnDevice, [workflow("Translate"), workflow("Far", provider: .codexCLI, engine: .parakeetUltra)])
        #expect(both.detail == "Not for Far, which uses Parakeet Ultra and a provider that isn't on this Mac.")

        let many = (1...4).map { workflow("W\($0)") } + [workflow("Cloud A", provider: .codexCLI), workflow("Cloud B", provider: .codexCLI)]
        let counted = note(.appleOnDevice, many)
        #expect(counted.message == "Works for 4 of 6 voice workflows.")
        #expect(counted.detail == "Not for the other 2, which use a provider that isn't on this Mac.")
    }

    @Test
    func overridesUseTheGlobalEndpoint() {
        // A workflow can pick OpenAI-compatible, but the server address is the one in Models.
        let pick = [workflow("Local", provider: .openAICompatible)]
        #expect(note(.appleOnDevice, "http://localhost:1234/v1", pick).isAvailable)
        #expect(note(.appleOnDevice, "https://api.example.com/v1", pick)
            == EarlyTransformationNote(isAvailable: false, message: cue, detail: nil))
    }

    @Test
    func namedProfilesUseTheirOwnEndpointAndFailClosedWhenMissing() {
        let localProfile = ProviderProfile(
            name: "Local Ollama",
            baseURL: "http://127.0.0.1:11434/v1",
            modelName: "llama3.2"
        )
        let remoteProfile = ProviderProfile(
            name: "Groq Cloud",
            baseURL: "https://api.groq.com/openai/v1",
            modelName: "llama-3.3-70b-versatile"
        )
        let profiles = ProviderProfileList(profiles: [localProfile, remoteProfile])

        let localWorkflow = Workflow(
            id: UUID(), name: "Local Flow", kind: translate, dictationLocaleID: "pt-BR",
            translationProvider: .openAICompatible, openAIProfileID: localProfile.id
        )
        let remoteWorkflow = Workflow(
            id: UUID(), name: "Cloud Flow", kind: translate, dictationLocaleID: "pt-BR",
            translationProvider: .openAICompatible, openAIProfileID: remoteProfile.id
        )
        let missingWorkflow = Workflow(
            id: UUID(), name: "Missing Flow", kind: translate, dictationLocaleID: "pt-BR",
            translationProvider: .openAICompatible, openAIProfileID: UUID()
        )

        // Local profile enables early transformation even when the default endpoint is cloud.
        let mixedFromCloud = EarlyTransformationNote.make(
            provider: .openAICompatible,
            baseURL: cloudURL,
            workflows: [workflow("Default"), localWorkflow],
            providerProfiles: profiles
        )
        #expect(mixedFromCloud == EarlyTransformationNote(
            isAvailable: true,
            message: "Works for Local Flow.",
            detail: "Not for Default, which uses a provider that isn't on this Mac."
        ))

        // Remote profile is skipped even when the default endpoint is loopback.
        let mixedFromLocal = EarlyTransformationNote.make(
            provider: .openAICompatible,
            baseURL: "http://localhost:11434/v1",
            workflows: [workflow("Default"), remoteWorkflow],
            providerProfiles: profiles
        )
        #expect(mixedFromLocal == EarlyTransformationNote(
            isAvailable: true,
            message: "Works for Default.",
            detail: "Not for Cloud Flow, which uses a provider that isn't on this Mac."
        ))

        // Dangling/missing profile fails closed as unavailable even when default endpoint is loopback.
        let missingResult = EarlyTransformationNote.make(
            provider: .openAICompatible,
            baseURL: "http://localhost:11434/v1",
            workflows: [missingWorkflow],
            providerProfiles: profiles
        )
        #expect(missingResult == EarlyTransformationNote(isAvailable: false, message: cue, detail: nil))

        // Two skipped workflows using local providers and downloaded speech models report only the speech model reason.
        let speechOnlySkipped = EarlyTransformationNote.make(
            provider: .openAICompatible,
            baseURL: cloudURL,
            workflows: [
                localWorkflow,
                Workflow(
                    id: UUID(), name: "Local Speech A", kind: translate, dictationLocaleID: "pt-BR",
                    translationProvider: .openAICompatible, openAIProfileID: localProfile.id,
                    speechEngine: .parakeetUltra
                ),
                Workflow(
                    id: UUID(), name: "Local Speech B", kind: translate, dictationLocaleID: "pt-BR",
                    translationProvider: .openAICompatible, openAIProfileID: localProfile.id,
                    speechEngine: .nemotronStreaming
                ),
            ],
            providerProfiles: profiles
        )
        #expect(speechOnlySkipped == EarlyTransformationNote(
            isAvailable: true,
            message: "Works for Local Flow.",
            detail: "Not for the other 2, which use a downloaded speech model."
        ))
    }
}

@MainActor
struct CaretFitRowTests {
    @Test
    func needsAccessibilityAndNotPaste() {
        #expect(CaretFitRow.isAvailable(.granted))
        for status in [PermissionStatusModel.Status.notRequested, .denied, .restricted, .unknown] {
            #expect(CaretFitRow.isAvailable(status) == false)
        }
        #expect(CaretFitRow.accessibilityCue == "Needs Accessibility to read the text around the cursor.")
        #expect(CaretFitRow.detail.contains("copies and pastes"))
    }
}

@MainActor
struct MishearingCheckCopyTests {
    private let english = Locale(identifier: "en_US")

    private func result(
        _ forms: [String],
        everyday: [String] = [],
        samples: Int = 2,
        exact: Int = 0,
        unavailable: [MishearingProbeLocaleIssue] = []
    ) -> MishearingProbeResult {
        var result = MishearingProbeResult(
            heardForms: forms,
            sampleCount: samples,
            exactMatchCount: exact,
            discardedSampleCount: 0,
            failedSampleCount: 0,
            unavailableLocales: unavailable
        )
        result.everydayForms = everyday
        return result
    }

    @Test
    func statusLineCoversEveryState() {
        typealias Status = MishearingCheckCopy.Status
        #expect(MishearingCheckCopy.status(for: .idle) == nil)
        #expect(MishearingCheckCopy.status(for: .running) == .checking)
        #expect(MishearingCheckCopy.status(for: .results(result(["Graffana"]))) == .heard(["Graffana"]))
        #expect(MishearingCheckCopy.status(for: .results(result([]))) == .noNewSuggestions)
        #expect(MishearingCheckCopy.status(for: .recognizedCorrectly(result([], exact: 2))) == .heardCorrectly)
        #expect(MishearingCheckCopy.status(for: .failed(.timedOut)) == .failed("Check took too long"))
        #expect(MishearingCheckCopy.status(for: .failed(.noUsableSamples)) == .failed("No clear result"))

        let noVoice = MishearingProbeLocaleIssue(localeID: "pt-BR", reason: .noVoice)
        let model = MishearingProbeLocaleIssue(localeID: "en-US", reason: .speechModelNotInstalled)
        #expect(MishearingCheckCopy.status(for: .unavailable([noVoice]), locale: english)
            == .notChecked("Couldn't check: no Portuguese (Brazil) voice"))
        #expect(MishearingCheckCopy.status(for: .unavailable([noVoice, model]), locale: english)
            == .notChecked("Couldn't check: no Portuguese (Brazil) voice, and more"))
    }

    @Test
    func tableTextIsShortAndDetailCarriesTheReason() {
        #expect(MishearingCheckCopy.text(for: .checking) == "Checking…")
        #expect(MishearingCheckCopy.text(for: .heard(["Graffana"])) == "1 suggestion")
        #expect(MishearingCheckCopy.text(for: .heard(["Graffana", "profile"])) == "2 suggestions")
        #expect(MishearingCheckCopy.text(for: .noNewSuggestions) == "Nothing new")
        #expect(MishearingCheckCopy.text(for: .heardCorrectly) == "Heard correctly")
        #expect(MishearingCheckCopy.text(for: .notChecked("Couldn't check: no Portuguese (Brazil) voice")) == "Not checked")
        #expect(MishearingCheckCopy.detail(for: .notChecked("Couldn't check: no Portuguese (Brazil) voice"))
            == "Couldn't check: no Portuguese (Brazil) voice")
        #expect(MishearingCheckCopy.text(for: .failed("Check took too long")) == "Check failed")
        #expect(MishearingCheckCopy.detail(for: .failed("Check took too long")) == "Check took too long")
        #expect(MishearingCheckCopy.detail(for: .heardCorrectly) == nil)
    }

    @Test
    func issuesAreListedOnceWithTheirFix() {
        let noVoice = MishearingProbeLocaleIssue(localeID: "pt-BR", reason: .noVoice)
        let permissionPT = MishearingProbeLocaleIssue(localeID: "pt-BR", reason: .speechPermissionRequired)
        let permissionEN = MishearingProbeLocaleIssue(localeID: "en-US", reason: .speechPermissionRequired)
        let states: [MishearingCheckCopy.TermState] = [
            .unavailable([noVoice, permissionPT]),
            .unavailable([noVoice, permissionEN]),
            .results(result(["Graffana"], unavailable: [noVoice])),
            .recognizedCorrectly(result([], exact: 2)),
            .idle,
        ]
        #expect(MishearingCheckCopy.issues(in: states) == [noVoice, permissionPT])

        #expect(MishearingCheckCopy.issueText(noVoice, locale: english)
            == "No system voice for Portuguese (Brazil). Add one in System Settings > Accessibility > Spoken Content.")
        #expect(MishearingCheckCopy.fix(for: noVoice) == .openSpokenContent)
        #expect(MishearingCheckCopy.fix(for: permissionPT) == .openPrivacy)
        let model = MishearingProbeLocaleIssue(localeID: "en-US", reason: .speechModelNotInstalled)
        #expect(MishearingCheckCopy.fix(for: model) == .openWorkflow(localeID: "en-US"))
        #expect(MishearingCheckCopy.issueText(model, locale: english)
            == "The English (United States) speech model isn't installed. Open a workflow that dictates in English (United States) to download it.")
        #expect(MishearingCheckCopy.fix(for: MishearingProbeLocaleIssue(localeID: "xx", reason: .unsupportedLocale)) == MishearingCheckCopy.Fix.none)
    }

    @Test
    func summaryCountsOnlyWhatWasChecked() {
        #expect(MishearingCheckCopy.summary(of: [.idle, .running]) == nil)
        let states: [MishearingCheckCopy.TermState] = [
            .results(result(["Graffana"])),
            .results(result([])),
            .recognizedCorrectly(result([], exact: 2)),
            .recognizedCorrectly(result([], exact: 2)),
            .unavailable([]),
            .failed(.synthesisFailed),
        ]
        #expect(MishearingCheckCopy.summary(of: states) == "1 with suggestions, 2 heard correctly, 2 not checked")
    }

    @Test
    func descriptionNamesTheLanguagesAndBlockedStates() {
        #expect(MishearingCheckCopy.description(localeIDs: ["en-US", "pt-BR"], isForegroundActive: false, locale: english)
            == "A system voice says each term in English (United States) and Portuguese (Brazil), and dictation writes down what it hears.")
        #expect(MishearingCheckCopy.languageList(["en-US", "pt-BR", "es-ES"], locale: english)
            == "English (United States), Portuguese (Brazil), and Spanish (Spain)")
        #expect(MishearingCheckCopy.description(localeIDs: [], isForegroundActive: false)
            == "Needs a voice workflow. Its dictation language is the one checked.")
        #expect(MishearingCheckCopy.description(localeIDs: ["en-US"], isForegroundActive: true)
            == "Not while you dictate. Check again when it's done.")
        #expect(MishearingCheckCopy.progressText(.init(done: 3, total: 12)) == "3 of 12")
        #expect(MishearingCheckCopy.progressText(.init(done: 0, total: 1)) == "Checking 1 term…")
    }

    @Test
    func everydayFormsAreLabeledAndConfirmed() {
        #expect(MishearingCheckCopy.addLabel(form: "those", term: "OAuth", isEveryday: true)
            == "Add everyday words “those” as a sounds-like for OAuth")
        #expect(MishearingCheckCopy.addLabel(form: "Graffana", term: "Grafana", isEveryday: false)
            == "Add “Graffana” as a sounds-like for Grafana")
        let copy = MishearingCheckCopy.everydayConfirmation(form: "those", term: "OAuth")
        #expect(copy.message == "Add “those” as a sounds-like for OAuth?")
        #expect(copy.detail.contains("ordinary sentences"))
        #expect(copy.detail.contains("Transcribe and downloaded speech models"))
        #expect(MishearingCheckCopy.everydayHelp().contains("Transcribe and downloaded speech models"))
    }
}

struct GlossaryImportCopyTests {
    @Test func summaryCoversSingularPluralExtrasAndNoOpStates() {
        #expect(
            GlossaryImportCopy.alert(for: GlossaryImportResult(addedTerms: 1))
                == .init(title: "Glossary imported", message: "1 term added.")
        )
        #expect(
            GlossaryImportCopy.alert(for: GlossaryImportResult(
                addedTerms: 2, updatedTerms: 1, addedReplacements: 3
            )) == .init(
                title: "Glossary imported",
                message: "2 terms added, 1 term updated, 3 replacements added."
            )
        )
        #expect(
            GlossaryImportCopy.alert(for: GlossaryImportResult(
                updatedTerms: 2, existingTerms: 1, addedReplacements: 1, existingReplacements: 2, skippedRows: 1
            )) == .init(
                title: "Glossary imported",
                message: "2 terms updated, 1 replacement added (3 already present, 1 unusable row skipped)."
            )
        )
        #expect(
            GlossaryImportCopy.alert(for: GlossaryImportResult(existingTerms: 2, skippedRows: 3))
                == .init(
                    title: "Nothing new to import",
                    message: "Nothing new was added (2 already present, 3 unusable rows skipped)."
                )
        )
        #expect(
            GlossaryImportCopy.alert(for: GlossaryImportResult())
                == .init(
                    title: "Nothing new to import",
                    message: "Everything in this file is already in your glossary."
                )
        )
    }

    @Test func everyImportErrorMapsToAClearMessage() {
        let expected: [(GlossaryImportError, String)] = [
            (.unreadableFile, "The file couldn't be read."),
            (.tooLarge, "The file is larger than 1 MB."),
            (.notUTF8, "The file isn't UTF-8 text."),
            (.malformedCSV, "The CSV file has malformed quotes."),
            (.unusableHeader, "The CSV header has duplicate or incomplete columns. Use Term/Sounds like, Heard/Replace with, or no header."),
            (.tooManyRows, "The file has more than 5,000 entries."),
            (.unreadableJSON, "The JSON file isn't a valid glossary export."),
            (.newerVersion, "This file was exported by a newer version of Syrup."),
            (.nothingToImport, "The file has no usable terms or replacements to import."),
            (.protectedByNewerVersion, "Your saved glossary data was written by a newer version of Syrup and can't be modified by this build."),
        ]
        for (error, message) in expected {
            #expect(GlossaryImportCopy.alert(for: error) == .init(title: "Couldn't import glossary", message: message))
        }
    }
}

struct RetiredLearningCopyTests {
    /// The row names only what is left, so it never says recordings remain when only the model does.
    @Test func theLeftoverRowNamesOnlyWhatIsLeft() {
        let support = URL(filePath: "/Syrup", directoryHint: .isDirectory)
        let recordings = support.appending(path: "Recordings"), model = support.appending(path: "WhisperModels")
        #expect(RetiredGlossaryLearning.leftoverDescription(for: [recordings, model])
            == "Recordings and a comparison model from an earlier version may still be on this Mac. Syrup could not delete them yet and tries again at each launch.")
        #expect(RetiredGlossaryLearning.leftoverDescription(for: [recordings])
            == "Recordings from an earlier version may still be on this Mac. Syrup could not delete them yet and tries again at each launch.")
        #expect(RetiredGlossaryLearning.leftoverDescription(for: [model])
            == "A comparison model from an earlier version may still be on this Mac. Syrup could not delete it yet and tries again at each launch.")
    }
}

@MainActor
struct WorkflowDeliveryUITests {
    @Test func workflowDeliveryRowLabelsChoicesTitlesCaptionsAndAccessibility() {
        #expect(WorkflowDeliveryRow.accessibilityCue == "Needs Accessibility. Until it's allowed, results are only copied.")
        #expect(WorkflowDeliveryRow.selectionReplaceNote == "Pasting can replace highlighted text.")

        // Sentence labels across all 6 combinations
        #expect(WorkflowDeliveryRow.sentenceLabel(.inherit, globalPastes: false) == "copy it")
        #expect(WorkflowDeliveryRow.sentenceLabel(.inherit, globalPastes: true) == "paste it")
        #expect(WorkflowDeliveryRow.sentenceLabel(.paste, globalPastes: false) == "always paste it")
        #expect(WorkflowDeliveryRow.sentenceLabel(.paste, globalPastes: true) == "always paste it")
        #expect(WorkflowDeliveryRow.sentenceLabel(.copyOnly, globalPastes: false) == "only copy it")
        #expect(WorkflowDeliveryRow.sentenceLabel(.copyOnly, globalPastes: true) == "only copy it")

        // Sentence choices including startsGroup divider before explicit overrides
        let offChoices = WorkflowDeliveryRow.sentenceChoices(globalPastes: false)
        #expect(offChoices.map(\.value) == [.inherit, .paste, .copyOnly])
        #expect(offChoices.map(\.title) == ["Default (copy it)", "always paste it", "only copy it"])
        #expect(offChoices.map(\.startsGroup) == [false, true, false])

        let onChoices = WorkflowDeliveryRow.sentenceChoices(globalPastes: true)
        #expect(onChoices.map(\.value) == [.inherit, .paste, .copyOnly])
        #expect(onChoices.map(\.title) == ["Default (paste it)", "always paste it", "only copy it"])
        #expect(onChoices.map(\.startsGroup) == [false, true, false])

        // Picker Default title
        #expect(WorkflowDeliveryRow.defaultTitle(globalPastes: false) == "Default (Copy only)")
        #expect(WorkflowDeliveryRow.defaultTitle(globalPastes: true) == "Default (Paste)")

        // Captions with and without selection-replace warning
        #expect(WorkflowDeliveryRow.caption(.inherit, replacesSelection: false, pastes: false) == "Follows the Delivery tab")
        #expect(WorkflowDeliveryRow.caption(.inherit, replacesSelection: false, pastes: true) == "Follows the Delivery tab")
        #expect(WorkflowDeliveryRow.caption(.inherit, replacesSelection: true, pastes: false) == "Follows the Delivery tab")
        #expect(WorkflowDeliveryRow.caption(.inherit, replacesSelection: true, pastes: true)
            == "Follows the Delivery tab. Pasting can replace highlighted text.")

        #expect(WorkflowDeliveryRow.caption(.paste, replacesSelection: false, pastes: true)
            == "Pastes even when the Delivery tab only copies")
        #expect(WorkflowDeliveryRow.caption(.paste, replacesSelection: true, pastes: false)
            == "Pastes even when the Delivery tab only copies")
        #expect(WorkflowDeliveryRow.caption(.paste, replacesSelection: true, pastes: true)
            == "Pastes even when the Delivery tab only copies. Pasting can replace highlighted text.")

        #expect(WorkflowDeliveryRow.caption(.copyOnly, replacesSelection: false, pastes: false)
            == "Only copied, even when the Delivery tab pastes")
        #expect(WorkflowDeliveryRow.caption(.copyOnly, replacesSelection: true, pastes: false)
            == "Only copied, even when the Delivery tab pastes")

        // Accessibility matrix
        #expect(WorkflowDeliveryRow.needsAccessibility(pastes: true, accessibility: .granted) == false)
        #expect(WorkflowDeliveryRow.needsAccessibility(pastes: false, accessibility: .granted) == false)
        for status in [PermissionStatusModel.Status.notRequested, .denied, .restricted, .unknown] {
            #expect(WorkflowDeliveryRow.needsAccessibility(pastes: true, accessibility: status))
            #expect(WorkflowDeliveryRow.needsAccessibility(pastes: false, accessibility: status) == false)
        }
    }

    @Test func workflowBindingsDeliveryOverrideMutatesOnlyTargetAndFiresCallbackAccurately() throws {
        let suite = testDomainName("WorkflowDeliveryBindings")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        let active = Workflow(
            id: UUID(), name: "Active", kind: .custom(instruction: "A", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil, deliveryOverride: .inherit
        )
        let target = Workflow(
            id: UUID(), name: "Target", kind: .custom(instruction: "T", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil, deliveryOverride: .inherit
        )
        settings.workflowList = WorkflowList(workflows: [active, target], activeWorkflowID: active.id)
        settings.autoPasteEnabled = false

        let assetManager = TranscriberAssetManager(prepare: { .installed($0) })
        let catalog = SpeechModelCatalog(managers: [:], transcribers: [:])
        let bindings = WorkflowBindings(settings: settings, workflowID: target.id, assetManager: assetManager, speechModels: catalog)

        var pastePrompts = 0
        let binding = bindings.deliveryOverride { pastePrompts += 1 }

        #expect(binding.wrappedValue == .inherit)
        #expect(bindings.pastesResult == false)

        // Setting .paste with global off updates only target, leaves active and global untouched, prompts once
        binding.wrappedValue = .paste
        #expect(settings.workflow(id: target.id).deliveryOverride == .paste)
        #expect(settings.workflow(id: active.id).deliveryOverride == .inherit)
        #expect(settings.autoPasteEnabled == false)
        #expect(bindings.pastesResult)
        #expect(pastePrompts == 1)

        // Re-selecting same override (.paste -> .paste) does not prompt again
        binding.wrappedValue = .paste
        #expect(pastePrompts == 1)

        // Switching .paste -> .copyOnly updates without prompting
        binding.wrappedValue = .copyOnly
        #expect(settings.workflow(id: target.id).deliveryOverride == .copyOnly)
        #expect(bindings.pastesResult == false)
        #expect(pastePrompts == 1)

        // Switching .copyOnly -> .inherit while global is off does NOT prompt
        binding.wrappedValue = .inherit
        #expect(settings.workflow(id: target.id).deliveryOverride == .inherit)
        #expect(pastePrompts == 1)

        // Switching .inherit -> .copyOnly while global is on does NOT prompt
        settings.autoPasteEnabled = true
        binding.wrappedValue = .copyOnly
        #expect(settings.workflow(id: target.id).deliveryOverride == .copyOnly)
        #expect(bindings.pastesResult == false)
        #expect(pastePrompts == 1)

        // Switching .copyOnly -> .inherit while global is on DOES prompt once
        binding.wrappedValue = .inherit
        #expect(settings.workflow(id: target.id).deliveryOverride == .inherit)
        #expect(bindings.pastesResult)
        #expect(pastePrompts == 2)

        // Switching .inherit -> .paste while global is on DOES prompt once
        binding.wrappedValue = .paste
        #expect(settings.workflow(id: target.id).deliveryOverride == .paste)
        #expect(pastePrompts == 3)

        // Switching .paste -> .inherit while global is on does NOT prompt (was already resolving to paste)
        binding.wrappedValue = .inherit
        #expect(settings.workflow(id: target.id).deliveryOverride == .inherit)
        #expect(pastePrompts == 3)

        // Stale / deleted workflowID never mutates active workflow and never prompts
        settings.deleteWorkflow(id: target.id)
        settings.autoPasteEnabled = false
        binding.wrappedValue = .paste
        #expect(settings.workflow(id: active.id).deliveryOverride == .inherit)
        #expect(pastePrompts == 3)
    }

    @Test func deliveryRouteCopyCoversGlobalOverridesPinningAndAccessibility() {
        #expect(DeliveryRouteCopy.summary(
            globalPastes: true, anyWorkflowPastes: true, pinDeliveryTarget: true, accessibility: .granted
        ) == .init(text: "Pasted into the editor you started in", isPrimary: true))

        #expect(DeliveryRouteCopy.summary(
            globalPastes: true, anyWorkflowPastes: true, pinDeliveryTarget: false, accessibility: .granted
        ) == .init(text: "Pasted into the app in front", isPrimary: true))

        #expect(DeliveryRouteCopy.summary(
            globalPastes: true, anyWorkflowPastes: true, pinDeliveryTarget: true, accessibility: .notRequested
        ) == .init(text: "Not pasted until Accessibility is allowed", isPrimary: false))

        #expect(DeliveryRouteCopy.summary(
            globalPastes: false, anyWorkflowPastes: true, pinDeliveryTarget: true, accessibility: .denied
        ) == .init(text: "Not pasted until Accessibility is allowed", isPrimary: false))

        #expect(DeliveryRouteCopy.summary(
            globalPastes: false, anyWorkflowPastes: true, pinDeliveryTarget: true, accessibility: .granted
        ) == .init(text: "Pasted only by workflows set to Paste", isPrimary: true))

        #expect(DeliveryRouteCopy.summary(
            globalPastes: false, anyWorkflowPastes: false, pinDeliveryTarget: true, accessibility: .granted
        ) == .init(text: "Not pasted. Press ⌘V yourself.", isPrimary: false))

        #expect(DeliveryRouteCopy.summary(
            globalPastes: false, anyWorkflowPastes: false, pinDeliveryTarget: true, accessibility: .denied
        ) == .init(text: "Not pasted. Press ⌘V yourself.", isPrimary: false))

        #expect(DeliveryRouteCopy.summary(
            globalPastes: true, anyWorkflowPastes: false, pinDeliveryTarget: true, accessibility: .denied
        ) == .init(text: "Not pasted. Press ⌘V yourself.", isPrimary: false))
    }

    @Test func workflowBindingsPolishKindOptionTransitionsToneSharingAndStaleIDGuard() throws {
        let suite = testDomainName("PolishBindings")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(WorkflowBindings.KindOption.allCases == [.translation, .polish, .custom, .transcribeOnly])
        #expect(WorkflowBindings.KindOption.allCases.map(\.id) == ["translation", "polish", "custom", "transcribeOnly"])
        #expect(WorkflowBindings.KindOption.allCases.map(\.displayName) == [
            "Translate", "Polish", "Custom instruction", "Transcribe",
        ])
        #expect(PolishIntensity.light.caption == "Fix punctuation, typos, and fillers while keeping your words.")
        #expect(PolishIntensity.standard.caption == "Smooth grammar and phrasing while keeping your voice.")
        #expect(PolishIntensity.heavy.caption == "Restructure sentences and paragraphs for clarity.")

        // WorkflowKind tone helpers across all 4 kinds
        let translateKind = WorkflowKind.translation(targetLanguage: "French", tonePreset: .friendly, customToneText: "draft")
        #expect(translateKind.tone?.preset == .friendly)
        #expect(translateKind.tone?.customText == "draft")
        #expect(translateKind.replacingTone(preset: .concise) == .translation(targetLanguage: "French", tonePreset: .concise, customToneText: "draft"))
        #expect(translateKind.replacingTone(customText: "new") == .translation(targetLanguage: "French", tonePreset: .friendly, customToneText: "new"))

        let polishKind = WorkflowKind.polish(intensity: .heavy, tonePreset: .casual, customToneText: "keep")
        #expect(polishKind.tone?.preset == .casual)
        #expect(polishKind.tone?.customText == "keep")
        #expect(polishKind.replacingTone(preset: .professional) == .polish(intensity: .heavy, tonePreset: .professional, customToneText: "keep"))
        #expect(polishKind.replacingTone(customText: "edited") == .polish(intensity: .heavy, tonePreset: .casual, customToneText: "edited"))

        let customKind = WorkflowKind.custom(instruction: "Do X", enforceOutputContract: false)
        #expect(customKind.tone == nil)
        #expect(customKind.replacingTone(preset: .concise, customText: "x") == customKind)

        let transcribeKind = WorkflowKind.transcribeOnly(cleanup: false, spokenSymbols: true)
        #expect(transcribeKind.tone == nil)
        #expect(transcribeKind.replacingTone(preset: .concise, customText: "x") == transcribeKind)

        // Bindings behavior
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.targetLanguage = "German"
        settings.tonePreset = .professional
        settings.customToneText = "Global draft"

        let active = Workflow(
            id: UUID(), name: "Active", kind: translateKind, dictationLocaleID: "en-US", translationProvider: nil
        )
        let target = Workflow(
            id: UUID(), name: "Target", kind: translateKind, dictationLocaleID: "en-US", translationProvider: nil
        )
        settings.workflowList = WorkflowList(workflows: [active, target], activeWorkflowID: active.id)

        let assetManager = TranscriberAssetManager(prepare: { .installed($0) })
        let catalog = SpeechModelCatalog(managers: [:], transcribers: [:])
        let bindings = WorkflowBindings(settings: settings, workflowID: target.id, assetManager: assetManager, speechModels: catalog)

        // Same-option re-selection on Translate is a no-op
        #expect(bindings.kind.wrappedValue == .translation)
        #expect(bindings.intensity.wrappedValue == .standard)
        bindings.intensity.wrappedValue = .heavy
        #expect(settings.workflow(id: target.id).kind == translateKind)
        bindings.kind.wrappedValue = .translation
        #expect(settings.workflow(id: target.id).kind == translateKind)

        // Translate -> Polish preserves (tonePreset, customToneText) and starts at .standard
        bindings.kind.wrappedValue = .polish
        #expect(settings.workflow(id: target.id).kind == .polish(intensity: .standard, tonePreset: .friendly, customToneText: "draft"))
        #expect(bindings.kind.wrappedValue == .polish)
        #expect(bindings.showsSpokenEdits == true)

        // Intensity, tonePreset, customToneText mutate Polish while preserving sibling fields
        bindings.intensity.wrappedValue = .heavy
        #expect(bindings.intensity.wrappedValue == .heavy)
        bindings.tonePreset.wrappedValue = .custom
        bindings.customToneText.wrappedValue = "Crisp memo"
        #expect(settings.workflow(id: target.id).kind == .polish(intensity: .heavy, tonePreset: .custom, customToneText: "Crisp memo"))

        // Same-option re-selection on Polish is a no-op (keeps .heavy + custom tone)
        bindings.kind.wrappedValue = .polish
        #expect(settings.workflow(id: target.id).kind == .polish(intensity: .heavy, tonePreset: .custom, customToneText: "Crisp memo"))

        // showsSpokenEdits is false for selection Polish and true for voice Polish
        bindings.input.wrappedValue = .selection
        #expect(bindings.showsSpokenEdits == false)
        bindings.input.wrappedValue = .voice
        #expect(bindings.showsSpokenEdits == true)

        // Polish -> Translate preserves (tonePreset, customToneText) and uses settings.targetLanguage
        bindings.kind.wrappedValue = .translation
        #expect(settings.workflow(id: target.id).kind == .translation(targetLanguage: "German", tonePreset: .custom, customToneText: "Crisp memo"))
        bindings.tonePreset.wrappedValue = .concise
        bindings.customToneText.wrappedValue = "Edited draft"
        #expect(settings.workflow(id: target.id).kind == .translation(targetLanguage: "German", tonePreset: .concise, customToneText: "Edited draft"))

        // Switching to Custom defaults enforceOutputContract: true; re-selecting Custom is a no-op
        bindings.kind.wrappedValue = .custom
        #expect(settings.workflow(id: target.id).kind == .custom(instruction: "", enforceOutputContract: true))
        #expect(bindings.showsSpokenEdits == false)
        #expect(bindings.tonePreset.wrappedValue == .neutral)
        #expect(bindings.customToneText.wrappedValue == "")
        bindings.tonePreset.wrappedValue = .casual
        bindings.customToneText.wrappedValue = "ignored"
        settings.updateWorkflow(id: target.id) {
            $0.kind = .custom(instruction: "Keep me", enforceOutputContract: false)
        }
        bindings.kind.wrappedValue = .custom
        #expect(settings.workflow(id: target.id).kind == .custom(instruction: "Keep me", enforceOutputContract: false))

        // Custom -> Polish defaults to (.standard, .neutral, ""), ignoring global settings.tonePreset/customToneText
        bindings.kind.wrappedValue = .polish
        #expect(settings.workflow(id: target.id).kind == .polish(intensity: .standard, tonePreset: .neutral, customToneText: ""))

        // Switching to Transcribe defaults cleanup: true; re-selecting Transcribe is a no-op
        bindings.kind.wrappedValue = .transcribeOnly
        #expect(settings.workflow(id: target.id).kind == .transcribeOnly(cleanup: true, spokenSymbols: false))
        #expect(bindings.showsSpokenEdits == false)
        settings.updateWorkflow(id: target.id) {
            $0.kind = .transcribeOnly(cleanup: false, spokenSymbols: true)
        }
        bindings.kind.wrappedValue = .transcribeOnly
        #expect(settings.workflow(id: target.id).kind == .transcribeOnly(cleanup: false, spokenSymbols: true))

        // Transcribe -> Polish also defaults to (.standard, .neutral, "")
        bindings.kind.wrappedValue = .polish
        #expect(settings.workflow(id: target.id).kind == .polish(intensity: .standard, tonePreset: .neutral, customToneText: ""))

        // Stale-ID guard: deleting target prevents bindings.update from mutating activeWorkflow
        settings.deleteWorkflow(id: target.id)
        bindings.kind.wrappedValue = .custom
        bindings.intensity.wrappedValue = .light
        bindings.tonePreset.wrappedValue = .concise
        bindings.customToneText.wrappedValue = "Corrupted"
        #expect(settings.workflow(id: active.id).kind == translateKind)
    }
}

struct SpeechModelStatusCopyTests {
    @Test func statusLabelCoversEveryStateAndIdleUnloadFlag() {
        #expect(SpeechModelStatusCopy.statusLabel(state: .ready, unloadedWhileIdle: false) == "Ready")
        #expect(SpeechModelStatusCopy.statusLabel(state: .ready, unloadedWhileIdle: true) == "Ready")
        #expect(SpeechModelStatusCopy.statusLabel(state: .downloaded, unloadedWhileIdle: false) == "Downloaded")
        #expect(SpeechModelStatusCopy.statusLabel(state: .downloaded, unloadedWhileIdle: true) == "Unloaded, loads on next use")

        let unlabeled: [SpeechModelState] = [
            .unsupported,
            .notDownloaded,
            .downloading(0.5),
            .loading,
            .failed("Download failed."),
        ]
        for state in unlabeled {
            #expect(SpeechModelStatusCopy.statusLabel(state: state, unloadedWhileIdle: false) == nil)
            #expect(SpeechModelStatusCopy.statusLabel(state: state, unloadedWhileIdle: true) == nil)
        }
    }

    @Test func workflowCaptionCoversHardwareLanguageReadyDownloadedAndFallbackStates() {
        // Apple silicon requirement takes precedence.
        #expect(
            SpeechModelStatusCopy.workflowCaption(
                engine: .apple,
                state: nil,
                unloadedWhileIdle: false,
                allUnsupported: true,
                onlyAppleAvailable: true
            ) == "\(SpeechEngine.apple.tagline). Downloads need a Mac with Apple silicon."
        )

        // Language with no downloadable model.
        #expect(
            SpeechModelStatusCopy.workflowCaption(
                engine: .apple,
                state: nil,
                unloadedWhileIdle: false,
                allUnsupported: false,
                onlyAppleAvailable: true
            ) == "\(SpeechEngine.apple.tagline). No download supports this language."
        )

        // Ready streaming vs batch engines.
        #expect(
            SpeechModelStatusCopy.workflowCaption(
                engine: .nemotronStreaming,
                state: .ready,
                unloadedWhileIdle: false,
                allUnsupported: false,
                onlyAppleAvailable: false
            ) == "Nemotron Streaming 3.5 is ready and shows its own live words."
        )
        #expect(
            SpeechModelStatusCopy.workflowCaption(
                engine: .parakeetUltra,
                state: .ready,
                unloadedWhileIdle: false,
                allUnsupported: false,
                onlyAppleAvailable: false
            ) == "Parakeet Ultra is ready. Apple shows the live words."
        )

        // Downloaded: idle-unloaded vs waiting to load.
        #expect(
            SpeechModelStatusCopy.workflowCaption(
                engine: .parakeetUltra,
                state: .downloaded,
                unloadedWhileIdle: true,
                allUnsupported: false,
                onlyAppleAvailable: false
            ) == "Unloaded to save memory. The next dictation uses Apple speech while Parakeet Ultra reloads."
        )
        #expect(
            SpeechModelStatusCopy.workflowCaption(
                engine: .parakeetUltra,
                state: .downloaded,
                unloadedWhileIdle: false,
                allUnsupported: false,
                onlyAppleAvailable: false
            ) == "Parakeet Ultra is downloaded and will load when needed."
        )

        // Other states and built-in Apple fall back to engine tagline.
        for state: SpeechModelState? in [nil, .notDownloaded, .downloading(0.3), .loading, .failed("err"), .unsupported] {
            #expect(
                SpeechModelStatusCopy.workflowCaption(
                    engine: .parakeetUltra,
                    state: state,
                    unloadedWhileIdle: false,
                    allUnsupported: false,
                    onlyAppleAvailable: false
                ) == SpeechEngine.parakeetUltra.tagline
            )
        }
    }
}

struct HotkeySettingsCopyTests {
    @Test func hotkeyModeAndModifierCopyCoverEveryCombination() {
        #expect(HotkeySettingsCopy.modeCaption(.hold) == "Hold to record, release to finish")
        #expect(HotkeySettingsCopy.modeCaption(.toggle) == "Press once to start, again to finish")
        #expect(HotkeySettingsCopy.modeCaption(.hybrid) == "Tap to toggle hands-free, or hold to talk")

        #expect(HotkeySettingsCopy.modifierCaption(trigger: .off, mode: .hold) == "Use a modifier key on its own to start dictating")
        #expect(HotkeySettingsCopy.modifierCaption(trigger: .off, mode: .toggle) == "Use a modifier key on its own to start dictating")
        #expect(HotkeySettingsCopy.modifierCaption(trigger: .fn, mode: .hold) == "Hold Fn to talk, or double-tap to start and again to stop")
        #expect(HotkeySettingsCopy.modifierCaption(trigger: .fn, mode: .hybrid) == "Hold Fn to talk, or double-tap to start and again to stop")
        #expect(HotkeySettingsCopy.modifierCaption(trigger: .fn, mode: .toggle) == "Double-tap Fn to start, and tap once to stop")
        #expect(HotkeySettingsCopy.modifierCaption(trigger: .rightCommand, mode: .hold) == "Hold Right ⌘ briefly to talk, or double-tap for hands-free")
        #expect(HotkeySettingsCopy.modifierCaption(trigger: .rightCommand, mode: .hybrid) == "Hold Right ⌘ briefly to talk, or double-tap for hands-free")
        #expect(HotkeySettingsCopy.modifierCaption(trigger: .rightCommand, mode: .toggle) == "Double-tap Right ⌘ to start, and tap once to stop")
        #expect(HotkeySettingsCopy.modifierCaption(trigger: .rightOption, mode: .hold) == "Hold Right ⌥ briefly to talk, or double-tap for hands-free")
        #expect(HotkeySettingsCopy.modifierCaption(trigger: .rightOption, mode: .toggle) == "Double-tap Right ⌥ to start, and tap once to stop")

        #expect(HotkeySettingsCopy.tryItPrefix(for: .hold) == "Try it now. Hold")
        #expect(HotkeySettingsCopy.tryItPrefix(for: .toggle) == "Try it now. Press")
        #expect(HotkeySettingsCopy.tryItPrefix(for: .hybrid) == "Try it now. Tap or hold")

        #expect(HotkeySettingsCopy.readyDetail(modifierTrigger: .off, mode: .hold) == "Ready.")
        #expect(HotkeySettingsCopy.readyDetail(modifierTrigger: .fn, mode: .hold) == "Ready. Fn works too: hold it, or double-tap to start.")
        #expect(HotkeySettingsCopy.readyDetail(modifierTrigger: .rightCommand, mode: .hybrid) == "Ready. Right ⌘ works too: hold it, or double-tap to start.")
        #expect(HotkeySettingsCopy.readyDetail(modifierTrigger: .rightOption, mode: .toggle) == "Ready. Right ⌥ works too: double-tap to start.")

        #expect(HotkeySettingsCopy.pausedDetail(modifierTrigger: .off) == "Dictate and Revise do nothing until you resume.")
        #expect(HotkeySettingsCopy.pausedDetail(modifierTrigger: .fn) == "Dictate, Revise, and Fn do nothing until you resume.")
        #expect(HotkeySettingsCopy.pausedDetail(modifierTrigger: .rightCommand) == "Dictate, Revise, and Right ⌘ do nothing until you resume.")
        #expect(HotkeySettingsCopy.pausedDetail(modifierTrigger: .rightOption) == "Dictate, Revise, and Right ⌥ do nothing until you resume.")

        #expect(HotkeySettingsCopy.fnTipTitle == "Fn does something else too?")
        #expect(HotkeySettingsCopy.fnTipBody.contains("Press globe key to"))
        #expect(HotkeySettingsCopy.rightModifierTipTitle(for: .rightCommand) == "How Right ⌘ avoids normal shortcuts")
        #expect(HotkeySettingsCopy.rightModifierTipTitle(for: .rightOption) == "How Right ⌥ avoids normal shortcuts")
        #expect(HotkeySettingsCopy.rightModifierTipBody(for: .rightCommand).contains("Hold Right ⌘ briefly until the recording indicator appears, or double-tap for hands-free."))
        #expect(HotkeySettingsCopy.rightModifierTipBody(for: .rightOption).contains("AltGr"))
    }
}
