import Foundation
import Testing
@testable import Syrup

@MainActor
struct ProviderChoiceTests {
    @Test
    func workflowBindingsHandlesTypedProviderChoicesProfilesAndDanglingIDsWithoutMutatingOnRender() throws {
        let suite = testDomainName("WorkflowProviderChoice")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.translationProvider = .appleOnDevice

        let groq = ProviderProfile(
            name: "Groq Fast",
            baseURL: "https://api.groq.com/openai/v1",
            modelName: "llama-3.3-70b-versatile"
        )
        let ollama = ProviderProfile(
            name: "Local Ollama",
            baseURL: "http://localhost:11434/v1",
            modelName: "llama3.2"
        )

        let target = settings.activeWorkflow
        let assetManager = TranscriberAssetManager(prepare: { .installed($0) })
        let catalog = SpeechModelCatalog(managers: [:], transcribers: [:])
        let bindings = WorkflowBindings(
            settings: settings,
            workflowID: target.id,
            assetManager: assetManager,
            speechModels: catalog
        )

        // Initially inherits default (.appleOnDevice), with no profiles.
        #expect(bindings.providerChoice == .inherit)
        #expect(bindings.providerOverride.wrappedValue == .inherit)
        #expect(bindings.hasUnavailableProfile == false)
        #expect(bindings.providerLabel == "Apple On-Device")
        let noProfileChoices = bindings.providerChoices(claudeInstalled: false)
        #expect(noProfileChoices.map(\.title) == [
            "Default (Apple On-Device)",
            "OpenAI-compatible",
            "Codex CLI",
            "Apple On-Device",
        ])
        #expect(noProfileChoices.map(\.startsGroup) == [false, true, false, false])

        // Adding profiles adds a profile group and labels default OpenAI-compatible clearly.
        #expect(settings.addProviderProfile(groq))
        #expect(settings.addProviderProfile(ollama))
        let withProfileChoices = bindings.providerChoices(claudeInstalled: false)
        #expect(withProfileChoices.map(\.value) == [
            .inherit,
            .provider(.openAICompatible),
            .provider(.codexCLI),
            .provider(.appleOnDevice),
            .profile(groq.id),
            .profile(ollama.id),
        ])
        #expect(withProfileChoices.map(\.title) == [
            "Default (Apple On-Device)",
            "OpenAI-compatible (Default)",
            "Codex CLI",
            "Apple On-Device",
            "Groq Fast",
            "Local Ollama",
        ])
        #expect(withProfileChoices.map(\.startsGroup) == [false, true, false, false, true, false])

        // Selecting a named profile atomically sets translationProvider = .openAICompatible and openAIProfileID.
        bindings.providerOverride.wrappedValue = .profile(groq.id)
        #expect(settings.workflow(id: target.id).translationProvider == .openAICompatible)
        #expect(settings.workflow(id: target.id).openAIProfileID == groq.id)
        #expect(bindings.providerChoice == .profile(groq.id))
        #expect(bindings.providerLabel == "Groq Fast")
        #expect(bindings.hasUnavailableProfile == false)

        // Selecting an unknown profile ID is a no-op.
        bindings.providerOverride.wrappedValue = .profile(UUID())
        #expect(settings.workflow(id: target.id).openAIProfileID == groq.id)

        // Switching from a named profile to default OpenAI-compatible clears openAIProfileID.
        bindings.providerOverride.wrappedValue = .provider(.openAICompatible)
        #expect(settings.workflow(id: target.id).translationProvider == .openAICompatible)
        #expect(settings.workflow(id: target.id).openAIProfileID == nil)
        #expect(bindings.providerChoice == .provider(.openAICompatible))
        #expect(bindings.providerLabel == "OpenAI-compatible")

        // Switching to a named profile then back to .inherit clears both translationProvider and openAIProfileID.
        bindings.providerOverride.wrappedValue = .profile(ollama.id)
        #expect(settings.workflow(id: target.id).openAIProfileID == ollama.id)
        bindings.providerOverride.wrappedValue = .inherit
        #expect(settings.workflow(id: target.id).translationProvider == nil)
        #expect(settings.workflow(id: target.id).openAIProfileID == nil)

        // Switching to another provider clears openAIProfileID.
        bindings.providerOverride.wrappedValue = .profile(groq.id)
        bindings.providerOverride.wrappedValue = .provider(.codexCLI)
        #expect(settings.workflow(id: target.id).translationProvider == .codexCLI)
        #expect(settings.workflow(id: target.id).openAIProfileID == nil)

        // Dangling profile ID renders as "Unavailable profile" without mutating storage.
        let danglingID = UUID()
        settings.updateWorkflow(id: target.id) {
            $0.translationProvider = .openAICompatible
            $0.openAIProfileID = danglingID
        }
        #expect(bindings.hasUnavailableProfile)
        #expect(bindings.providerChoice == .profile(danglingID))
        #expect(bindings.providerLabel == WorkflowBindings.unavailableProfileTitle)
        let danglingChoices = bindings.providerChoices(claudeInstalled: false)
        #expect(danglingChoices[1] == MenuChoice(
            value: .profile(danglingID),
            title: WorkflowBindings.unavailableProfileTitle,
            startsGroup: true
        ))
        // Storage remains untouched after rendering projections.
        #expect(settings.workflow(id: target.id).openAIProfileID == danglingID)
    }

    @Test
    func providerProfileDeleteConfirmationCountsAffectedWorkflows() {
        let targetID = UUID()
        let otherID = UUID()
        let workflows = [
            Workflow(
                id: UUID(), name: "A",
                kind: .custom(instruction: "A", enforceOutputContract: true),
                dictationLocaleID: "en-US", translationProvider: .openAICompatible, openAIProfileID: targetID
            ),
            Workflow(
                id: UUID(), name: "B",
                kind: .custom(instruction: "B", enforceOutputContract: true),
                dictationLocaleID: "en-US", translationProvider: .openAICompatible, openAIProfileID: targetID
            ),
            Workflow(
                id: UUID(), name: "C",
                kind: .custom(instruction: "C", enforceOutputContract: true),
                dictationLocaleID: "en-US", translationProvider: .openAICompatible, openAIProfileID: otherID
            ),
        ]

        #expect(ProviderProfileCopy.affectedWorkflowCount(for: targetID, in: workflows) == 2)
        #expect(ProviderProfileCopy.affectedWorkflowCount(for: otherID, in: workflows) == 1)
        #expect(ProviderProfileCopy.affectedWorkflowCount(for: UUID(), in: workflows) == 0)

        let zero = ProviderProfileCopy.deleteConfirmation(profileName: "Groq", affectedWorkflowCount: 0)
        #expect(zero.message == "Delete “Groq”?")
        #expect(zero.detail == "Its saved API key will be removed. This can't be undone.")
        #expect(zero.confirmTitle == "Delete Profile")

        let one = ProviderProfileCopy.deleteConfirmation(profileName: "Groq", affectedWorkflowCount: 1)
        #expect(one.detail == "1 workflow using it will switch to the default OpenAI-compatible server, and its saved API key will be removed. This can't be undone.")

        let many = ProviderProfileCopy.deleteConfirmation(profileName: "Groq", affectedWorkflowCount: 2)
        #expect(many.detail == "2 workflows using it will switch to the default OpenAI-compatible server, and its saved API key will be removed. This can't be undone.")
    }
}
