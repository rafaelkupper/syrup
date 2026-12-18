import Foundation
import Testing
@testable import Syrup

struct ProviderProfileTests {
    @Test
    func displayNameTrimsAndFallsBackToUntitled() {
        let named = ProviderProfile(
            name: "  Cerebras Fast  ",
            baseURL: "https://api.cerebras.ai/v1",
            modelName: "llama-3.3-70b"
        )
        let blank = ProviderProfile(
            name: "  \n\t ",
            baseURL: "https://api.openai.com/v1",
            modelName: "gpt-4o-mini"
        )

        #expect(named.displayName == "Cerebras Fast")
        #expect(blank.displayName == ProviderProfile.untitledName)
    }

    @Test
    func providerProfileEncodesOnlyNonSecretFields() throws {
        let id = UUID()
        let profile = ProviderProfile(
            id: id,
            name: "Local Ollama",
            baseURL: "http://localhost:11434/v1",
            modelName: "llama3.2"
        )
        let data = try JSONEncoder().encode(profile)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["id", "name", "baseURL", "modelName"])

        let decoded = try JSONDecoder().decode(ProviderProfile.self, from: data)
        #expect(decoded == profile)
    }

    @Test
    func openAIEndpointAccountMapsDefaultAndProfileIDs() {
        let id = UUID()
        let defaultEndpoint = OpenAIEndpoint(
            profileID: nil,
            baseURL: "https://api.openai.com/v1",
            modelName: "gpt-4o-mini"
        )
        let namedEndpoint = OpenAIEndpoint(
            profileID: id,
            baseURL: "https://api.groq.com/openai/v1",
            modelName: "llama-3.3-70b-versatile"
        )

        #expect(defaultEndpoint.account == .defaultServer)
        #expect(namedEndpoint.account == .profile(id))
    }

    @Test(arguments: [
        "https://api.openai.com/v1",
        "  https://api.groq.com/openai/v1  ",
        "http://localhost:11434/v1",
        "http://127.0.0.1:8080/custom/prefix",
        "http://[::1]:11434/v1",
        "https://example.com/@org/v1",
        "https://example.com:8443",
        "HTTP://LOCALHOST:8000/v1",
    ])
    func validEndpointURLsAreAccepted(url: String) {
        #expect(OpenAIEndpoint.isValidEndpointURL(url))
    }

    @Test(arguments: [
        "",
        "   ",
        "ftp://example.com/v1",
        "file:///etc/passwd",
        "https://",
        "https:///v1",
        "http://:8080/v1",
        "http://[]/v1",
        "https://user:pass@example.com/v1",
        "https://user@example.com/v1",
        "https://@example.com/v1",
        "https://:pass@example.com/v1",
        "https://example.com/v1?key=1",
        "https://example.com/v1?",
        "https://example.com/v1#section",
        "https://example.com/v1#",
        "https://example.com/v1 space",
        "https://example.com/v1\nline",
        "https://example.com/v1\u{0000}",
        "api.openai.com/v1",
    ])
    func invalidEndpointURLsAreRejected(url: String) {
        #expect(OpenAIEndpoint.isValidEndpointURL(url) == false)
    }

    @Test
    func profileListDeduplicatesEnforcesCapAndResolvesEndpoints() throws {
        let firstID = UUID()
        let secondID = UUID()
        let missingID = UUID()
        let first = ProviderProfile(
            id: firstID,
            name: "Groq",
            baseURL: "https://api.groq.com/openai/v1",
            modelName: "llama-3.3-70b-versatile"
        )
        let duplicate = ProviderProfile(
            id: firstID,
            name: "Duplicate Groq",
            baseURL: "https://duplicate.example.com/v1",
            modelName: "other"
        )

        var list = ProviderProfileList(profiles: [first, duplicate])
        #expect(list.version == ProviderProfileList.currentVersion)
        #expect(list.profiles == [first])
        #expect(list.profile(id: firstID) == first)
        #expect(list.profile(id: missingID) == nil)

        // Codable round-trip deduplicates first-seen IDs and requires version & profiles.
        let duplicatePayload = Data("""
        {
          "version": 1,
          "profiles": [
            {"id": "\(firstID.uuidString)", "name": "Groq", "baseURL": "https://api.groq.com/openai/v1", "modelName": "llama-3.3-70b-versatile"},
            {"id": "\(firstID.uuidString)", "name": "Second", "baseURL": "https://other.example/v1", "modelName": "m2"}
          ]
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(ProviderProfileList.self, from: duplicatePayload)
        #expect(decoded == list)

        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(ProviderProfileList.self, from: Data(#"{"profiles":[]}"#.utf8))
        }

        // Endpoint resolution: nil -> default, known -> profile, unknown -> nil (fail closed).
        #expect(
            list.endpoint(
                for: nil,
                defaultBaseURL: "https://api.openai.com/v1",
                defaultModelName: "gpt-4o-mini"
            ) == OpenAIEndpoint(
                profileID: nil,
                baseURL: "https://api.openai.com/v1",
                modelName: "gpt-4o-mini"
            )
        )
        #expect(
            list.endpoint(
                for: firstID,
                defaultBaseURL: "https://api.openai.com/v1",
                defaultModelName: "gpt-4o-mini"
            ) == OpenAIEndpoint(
                profileID: firstID,
                baseURL: "https://api.groq.com/openai/v1",
                modelName: "llama-3.3-70b-versatile"
            )
        )
        #expect(
            list.endpoint(
                for: missingID,
                defaultBaseURL: "https://api.openai.com/v1",
                defaultModelName: "gpt-4o-mini"
            ) == nil
        )

        // Add, update, remove behavior.
        let addedDuplicate = list.add(first)
        #expect(addedDuplicate == false)
        let second = ProviderProfile(
            id: secondID,
            name: "Ollama",
            baseURL: "http://localhost:11434/v1",
            modelName: "llama3.2"
        )
        let addedSecond = list.add(second)
        #expect(addedSecond)
        #expect(list.profiles == [first, second])

        var editedSecond = second
        editedSecond.modelName = "qwen2.5"
        let updatedSecond = list.update(editedSecond)
        #expect(updatedSecond)
        #expect(list.profile(id: secondID)?.modelName == "qwen2.5")
        let updatedMissing = list.update(ProviderProfile(id: missingID, name: "Missing", baseURL: "https://x.invalid/v1", modelName: "m"))
        #expect(updatedMissing == false)

        let removedMissing = list.remove(id: missingID)
        #expect(removedMissing == false)
        let removedSecond = list.remove(id: secondID)
        #expect(removedSecond)
        #expect(list.profiles == [first])

        // Cap enforcement at maximumProfiles (100).
        var full = ProviderProfileList(
            profiles: (0..<ProviderProfileList.maximumProfiles).map { index in
                ProviderProfile(
                    name: "Profile \(index)",
                    baseURL: "https://example.com/v1",
                    modelName: "model-\(index)"
                )
            }
        )
        #expect(full.profiles.count == ProviderProfileList.maximumProfiles)
        let addedOverflow = full.add(ProviderProfile(name: "Overflow", baseURL: "https://example.com/v1", modelName: "m"))
        #expect(addedOverflow == false)
        #expect(full.profiles.count == ProviderProfileList.maximumProfiles)
    }

    @Test
    func uniqueNameHandlesBlankBaseCaseInsensitiveMatchesAndIncrementalSuffixes() {
        var list = ProviderProfileList()
        #expect(list.uniqueName(basedOn: "  ") == ProviderProfile.untitledName)
        #expect(list.uniqueName(basedOn: "  Groq  ") == "Groq")

        list.add(ProviderProfile(name: "groq", baseURL: "https://api.groq.com/openai/v1", modelName: "m"))
        #expect(list.uniqueName(basedOn: "Groq") == "Groq 2")

        list.add(ProviderProfile(name: "GROQ 2", baseURL: "https://api.groq.com/openai/v1", modelName: "m"))
        #expect(list.uniqueName(basedOn: "Groq") == "Groq 3")
    }

    @Test
    func workflowNormalizesOpenAIProfileIDAndClearsByProfileID() throws {
        let profileA = UUID()
        let profileB = UUID()

        var openAIWorkflow = Workflow(
            id: UUID(),
            name: "Fast",
            kind: .custom(instruction: "Fix typos.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            openAIProfileID: profileA
        )
        #expect(openAIWorkflow.openAIProfileID == profileA)

        // Switching to transcribeOnly clears provider and profile ID.
        openAIWorkflow.kind = .transcribeOnly(cleanup: true)
        #expect(openAIWorkflow.translationProvider == nil)
        #expect(openAIWorkflow.openAIProfileID == nil)

        // Non-OpenAI provider clears openAIProfileID on init and decode.
        let codexWorkflow = Workflow(
            id: UUID(),
            name: "Codex",
            kind: .custom(instruction: "Summarize.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .codexCLI,
            openAIProfileID: profileA
        )
        #expect(codexWorkflow.openAIProfileID == nil)

        let inheritedWorkflow = Workflow(
            id: UUID(),
            name: "Inherit",
            kind: .custom(instruction: "Summarize.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: nil,
            openAIProfileID: profileA
        )
        #expect(inheritedWorkflow.openAIProfileID == nil)

        let encodedWithInvalidProfile = Data("""
        {
          "id": "\(UUID().uuidString)",
          "name": "Decoded",
          "kind": {"custom": {"instruction": "Hi", "enforceOutputContract": true}},
          "dictationLocaleID": "en-US",
          "translationProvider": "claude_cli",
          "openAIProfileID": "\(profileA.uuidString)"
        }
        """.utf8)
        let decodedInvalid = try JSONDecoder().decode(Workflow.self, from: encodedWithInvalidProfile)
        #expect(decodedInvalid.openAIProfileID == nil)

        // Valid openAIProfileID round-trips cleanly.
        let validWorkflow = Workflow(
            id: UUID(),
            name: "Profiled",
            kind: .custom(instruction: "Translate.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            openAIProfileID: profileA
        )
        let roundTripped = try JSONDecoder().decode(Workflow.self, from: JSONEncoder().encode(validWorkflow))
        #expect(roundTripped == validWorkflow)
        #expect(roundTripped.openAIProfileID == profileA)

        // clearProviderProfile clears matching workflows while keeping translationProvider == .openAICompatible.
        let secondProfiled = Workflow(
            id: UUID(),
            name: "Other Profile",
            kind: .custom(instruction: "Edit.", enforceOutputContract: true),
            dictationLocaleID: "en-US",
            translationProvider: .openAICompatible,
            openAIProfileID: profileB
        )
        var list = WorkflowList(workflows: [validWorkflow, secondProfiled])
        let clearedMissing = list.clearProviderProfile(id: UUID())
        #expect(clearedMissing == false)
        #expect(list.workflows[0].openAIProfileID == profileA)
        #expect(list.workflows[1].openAIProfileID == profileB)

        let clearedProfileA = list.clearProviderProfile(id: profileA)
        #expect(clearedProfileA)
        #expect(list.workflows[0].translationProvider == .openAICompatible)
        #expect(list.workflows[0].openAIProfileID == nil)
        #expect(list.workflows[1].openAIProfileID == profileB)
    }

    @Test func builtInPresetsProduceValidUniqueProfiles() {
        let presets = ProviderProfilePreset.builtIn
        #expect(presets.count == 6)
        #expect(Set(presets.map(\.id)).count == presets.count)
        #expect(presets.map(\.id) == ["groq", "cerebras", "openrouter", "gemini", "ollama", "lm-studio"])

        var list = ProviderProfileList()
        for preset in presets {
            #expect(OpenAIEndpoint.isValidEndpointURL(preset.baseURL))
            #expect(preset.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)

            let firstID = UUID()
            let first = preset.makeProfile(existing: list, id: firstID)
            #expect(first.id == firstID)
            #expect(first.name == preset.name)
            #expect(first.baseURL == preset.baseURL)
            #expect(first.modelName == preset.modelName)
            let added = list.add(first)
            #expect(added)

            let second = preset.makeProfile(existing: list)
            #expect(second.name == "\(preset.name) 2")
            #expect(second.baseURL == preset.baseURL)
            #expect(second.modelName == preset.modelName)
        }
    }
}
