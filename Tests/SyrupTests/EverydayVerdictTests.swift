import Foundation
import Testing
@testable import Syrup

/// Whether a "sounds like" form is an everyday word comes from the system spell checker, which is slow.
/// Its answers are kept, so pressing the shortcut does not wait for it before the microphone opens.
@MainActor
struct EverydayVerdictTests {
    @Test func aWarmTriggerRunsNoSpellChecks() async {
        let checker = CountingWordChecker(everyday: ["those"])
        let settings = checker.makeSettings()
        settings.workflowList = WorkflowList(workflows: [transcribe()])
        settings.glossaryList = GlossaryList(terms: (0..<100).map {
            GlossaryTerm(term: "Term\($0)", mishearings: ["form \($0)", "other \($0)"])
        })
        let state = AppState.fixture(settings: settings, transcriber: FakeTranscriber(.suspended))
        func trigger() async -> [Correction]? {
            state.triggerPressed()
            let corrections = state.activeRun?.configuration.corrections
            state.cancelRequested()
            await state.waitForPendingWork()
            return corrections
        }

        let cold = await trigger()
        #expect(checker.calls.count == 200)
        checker.calls = []
        let warm = await trigger()
        #expect(checker.calls.isEmpty)
        #expect(warm == cold)
        #expect(warm?.count == 200)
    }

    @Test func warmingUpMakesTheFirstTriggerWarmToo() async {
        let checker = CountingWordChecker(everyday: ["those"])
        let settings = checker.makeSettings()
        settings.workflowList = WorkflowList(workflows: [transcribe()])
        settings.glossaryList = GlossaryList(terms: [GlossaryTerm(term: "OAuth", mishearings: ["Those", "oh off"])])

        await settings.warmEverydayVerdicts()
        #expect(checker.calls.map(\.form) == ["Those", "oh off"])
        checker.calls = []

        let inputs = settings.runInputs(for: settings.activeWorkflow)
        #expect(checker.calls.isEmpty)
        // The everyday word is left alone, and the other form is still corrected.
        #expect(RunConfigurationBuilder.configuration(for: inputs).corrections == [
            Correction(heard: "oh off", replacement: "OAuth"),
        ])

        // Nothing is left to check until something changes.
        await settings.warmEverydayVerdicts()
        #expect(checker.calls.isEmpty)
    }

    @Test func aGlossaryChangeChecksOnlyTheNewForms() async {
        let checker = CountingWordChecker()
        let settings = checker.makeSettings()
        settings.workflowList = WorkflowList(workflows: [transcribe()])
        let auth = GlossaryTerm(term: "OAuth", mishearings: ["oh off"])
        settings.glossaryList = GlossaryList(terms: [auth])
        await settings.warmEverydayVerdicts()
        checker.calls = []

        settings.glossaryList.terms.append(GlossaryTerm(term: "Syrup", mishearings: ["sirup"]))
        await settings.warmEverydayVerdicts()
        #expect(checker.calls.map(\.form) == ["sirup"])
        checker.calls = []

        // A form that is no longer used is forgotten, so it is checked again if it returns.
        settings.glossaryList = GlossaryList(terms: [])
        settings.glossaryList = GlossaryList(terms: [auth])
        await settings.warmEverydayVerdicts()
        #expect(checker.calls.map(\.form) == ["oh off"])
    }

    @Test func eachLanguageHasItsOwnVerdicts() async {
        // An ordinary word in Portuguese, and not in English.
        let checker = CountingWordChecker(everyday: ["pois"], in: "pt-BR")
        let settings = checker.makeSettings()
        settings.glossaryList = GlossaryList(terms: [GlossaryTerm(term: "Poise", mishearings: ["pois"])])
        settings.workflowList = WorkflowList(workflows: [transcribe("en-US")])
        await settings.warmEverydayVerdicts()

        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.dictationLocaleID = "pt-BR" }
        let portuguese = settings.runInputs(for: settings.activeWorkflow)
        #expect(checker.calls.map(\.localeID) == ["en-US", "pt-BR"])
        #expect(RunConfigurationBuilder.configuration(for: portuguese).corrections.isEmpty)

        settings.updateWorkflow(id: settings.activeWorkflow.id) { $0.dictationLocaleID = "en-US" }
        let english = settings.runInputs(for: settings.activeWorkflow)
        #expect(checker.calls.count == 2)
        #expect(RunConfigurationBuilder.configuration(for: english).corrections.count == 1)
    }

    /// Apple's engine takes the glossary itself and a model fixes what it still mishears. Selected text
    /// was never spoken.
    @Test(arguments: [WorkflowInput.voice, .selection])
    func warmingUpSkipsWorkflowsThatNeverUseTheVerdicts(input: WorkflowInput) async {
        let checker = CountingWordChecker(everyday: ["oh off"])
        let settings = checker.makeSettings()
        settings.glossaryList = GlossaryList(terms: [GlossaryTerm(term: "OAuth", mishearings: ["oh off"])])
        let polish = Workflow(
            id: UUID(), name: "Polish", kind: .polish(intensity: .light, tonePreset: .neutral, customToneText: ""),
            dictationLocaleID: "en-US", translationProvider: nil, input: input
        )
        settings.workflowList = WorkflowList(workflows: [polish])

        await settings.warmEverydayVerdicts()
        #expect(settings.runInputs(for: polish).excludedMishearings.isEmpty)
        #expect(checker.calls.isEmpty)
    }

    private func transcribe(_ localeID: String = "en-US") -> Workflow {
        Workflow(
            id: UUID(), name: "Transcribe", kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: localeID, translationProvider: nil
        )
    }
}

@MainActor
private final class CountingWordChecker {
    var calls: [(form: String, localeID: String)] = []
    private let everyday: Set<String>
    private let localeID: String

    init(everyday: Set<String> = [], in localeID: String = "en-US") {
        self.everyday = everyday
        self.localeID = localeID
    }

    func makeSettings() -> AppSettings {
        AppSettings(
            userDefaults: TestDefaults(suiteName: testDomainName("EverydayVerdicts"))!,
            defaultMicrophoneIDProvider: { "" },
            everydayWordChecker: { [self] form, localeID in
                calls.append((form, localeID))
                return localeID == self.localeID && everyday.contains(form.lowercased())
            }
        )
    }
}
