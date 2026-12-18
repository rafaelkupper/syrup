import AVFoundation
import Foundation
import KeyboardShortcuts
import Synchronization
import Testing
@testable import Syrup

/// Connection tests and saved credentials for the OpenAI-compatible provider.
@MainActor
struct ProviderCredentialTests {
    @Test func oldConnectionSuccessCannotReplaceNewFailure() async {
        let model = EndpointConnectionTest()
        let gate = ConnectionTestGate()
        let old = model.begin()
        let task = Task { await model.run(old) { await gate.wait() } }
        await gate.waitUntilStarted()
        let current = model.begin()
        await model.run(current) { throw TranslationError.apiKeyRejected }
        gate.resume()
        await task.value
        #expect(model.status == .failure("API key rejected"))
    }

    @Test func unreadableSavedKeyDoesNotFallBackToEnvironment() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: testDomainName("SyrupKeyReadCorrection"))
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = KeychainStore(service: "fixture", storageDirectory: directory)
        try store.save("fixture-value")
        try Data([0xff]).write(to: directory.appending(path: "fixture/apiKey.secret"))
        await #expect(throws: KeychainStoreError.readFailed) {
            _ = try await OpenAICompatibleSettingsConfigurationResolver.configuration(
                baseURLString: "https://original.invalid/v1", modelName: "fixture", keychainStore: store,
                environment: ["OPENAI_COMPATIBLE_URL": "https://fallback.invalid/v1",
                    "OPENAI_COMPATIBLE_MODEL": "fixture", "OPENAI_COMPATIBLE_API_KEY": "fixture-value"])
        }
    }

    @Test func changedEndpointIgnoresOldSuccessAndFailure() async {
        let model = EndpointConnectionTest()
        let old = model.begin()
        model.invalidate()
        var startedStaleRequest = false
        await model.run(old) { startedStaleRequest = true }
        #expect(!startedStaleRequest)
        #expect(model.status == .idle)
        let request = model.begin()
        await model.run(request) {
            model.invalidate()
            throw TranslationError.apiKeyRejected
        }
        #expect(model.status == .idle)
        let latest = model.begin()
        await model.run(latest) {}
        #expect(model.status == .success)
        model.invalidate()
        #expect(model.status == .idle)
    }

    @Test func failedCredentialDeletionMustNotLookSuccessful() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: testDomainName("SyrupCredentialAudit"))
        let secretDirectory = directory.appending(path: "audit")
        let secret = secretDirectory.appending(path: "apiKey.secret")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: secretDirectory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = KeychainStore(service: "audit", storageDirectory: directory)
        try store.save("fixture-value")
        #expect(try store.load() == "fixture-value")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secretDirectory.path)
        #expect(throws: KeychainStoreError.deleteFailed) { try store.delete() }
        #expect(throws: KeychainStoreError.readFailed) { _ = try store.load() }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: secretDirectory.path)
        let remainsOnDisk = FileManager.default.fileExists(atPath: secret.path)
        #expect(remainsOnDisk)
    }

    @Test func providerConfigurationIsFrozenBeforeTransformation() async throws {
        let settings = fixtureSettings()
        settings.baseURL = "https://snapshot.invalid/v1"
        settings.modelName = "original-model"
        let directory = FileManager.default.temporaryDirectory.appending(path: testDomainName("SyrupSnapshot"))
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SnapshotURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let provider = AppSettingsTransformerProvider(settings: settings,
            keychainStore: KeychainStore(storageDirectory: directory), session: session, environment: [:])
        let snapshot = provider.snapshot(for: .openAICompatible)
        settings.baseURL = "https://changed.invalid/v1"
        settings.modelName = "changed-model"
        let transformer = await snapshot.transformer(instruction: "fixture")
        let output = try await transformer.transform("fixture", instruction: "fixture")
        #expect(output == "snapshot.invalid original-model")
    }

    @Test func namedProfilesIsolateKeysDisableDebugEnvFallbackAndFailClosedWhenMissing() async throws {
        let profileID = UUID()
        let missingID = UUID()
        let account = KeychainStore.Account.profile(profileID)

        #expect(OpenAICompatibleSettingsConfigurationResolver.allowsEnvironmentFallback(for: .defaultServer, base: true))
        #expect(OpenAICompatibleSettingsConfigurationResolver.allowsEnvironmentFallback(for: .defaultServer, base: false) == false)
        #expect(OpenAICompatibleSettingsConfigurationResolver.allowsEnvironmentFallback(for: account, base: true) == false)
        #expect(OpenAICompatibleSettingsConfigurationResolver.allowsEnvironmentFallback(for: account, base: false) == false)

        let directory = FileManager.default.temporaryDirectory.appending(path: testDomainName("SyrupProfileCredentials"))
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = KeychainStore(service: "fixture", storageDirectory: directory)
        let defaultToken = "canary-\(UUID().uuidString)"
        let profileToken = "canary-\(UUID().uuidString)"
        let envToken = "canary-\(UUID().uuidString)"
        try store.save(defaultToken, for: .defaultServer)

        let debugEnv = [
            "OPENAI_COMPATIBLE_URL": "https://env-override.invalid/v1",
            "OPENAI_COMPATIBLE_MODEL": "env-model",
            "OPENAI_COMPATIBLE_API_KEY": envToken,
        ]

        // Sync and async resolvers never use Debug env fallback for named profiles, nor the default server key.
        let syncNoKey = try OpenAICompatibleSettingsConfigurationResolver.configuration(
            baseURLString: "https://profile.invalid/v1",
            modelName: "profile-model",
            savedAPIKey: "",
            account: account,
            environment: debugEnv,
            allowsEnvironmentFallback: true
        )
        #expect(syncNoKey.baseURL.absoluteString == "https://profile.invalid/v1")
        #expect(syncNoKey.model == "profile-model")
        #expect(syncNoKey.apiKey.isEmpty)

        let asyncNoKey = try await OpenAICompatibleSettingsConfigurationResolver.configuration(
            baseURLString: "https://profile.invalid/v1",
            modelName: "profile-model",
            keychainStore: store,
            account: account,
            environment: debugEnv,
            allowsEnvironmentFallback: true
        )
        #expect(asyncNoKey.baseURL.absoluteString == "https://profile.invalid/v1")
        #expect(asyncNoKey.model == "profile-model")
        #expect(asyncNoKey.apiKey.isEmpty)

        // Saving a key for the profile loads only that profile's key.
        try store.save(profileToken, for: account)
        let asyncWithKey = try await OpenAICompatibleSettingsConfigurationResolver.configuration(
            baseURLString: "https://profile.invalid/v1",
            modelName: "profile-model",
            keychainStore: store,
            account: account,
            environment: debugEnv,
            allowsEnvironmentFallback: true
        )
        let keyMatches = asyncWithKey.apiKey == profileToken
        #expect(keyMatches)

        // AppSettingsTransformerProvider freezes profile endpoint at snapshot time, ignores env fallback,
        // and fails closed on missing profile even when an injected transformer is present.
        let settings = fixtureSettings()
        settings.baseURL = "https://default.invalid/v1"
        settings.modelName = "default-model"
        let profile = ProviderProfile(
            id: profileID,
            name: "Fast Profile",
            baseURL: "https://profile-snapshot.invalid/v1",
            modelName: "profile-model-v1"
        )
        #expect(settings.addProviderProfile(profile))

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SnapshotURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let provider = AppSettingsTransformerProvider(
            settings: settings,
            keychainStore: store,
            session: session,
            environment: debugEnv
        )
        let resolvedConfig = try provider.openAICompatibleConfiguration(for: profileID)
        #expect(resolvedConfig.baseURL.host() == "profile-snapshot.invalid")
        #expect(resolvedConfig.model == "profile-model-v1")
        let resolvedKeyMatches = resolvedConfig.apiKey == profileToken
        #expect(resolvedKeyMatches)

        let snapshot = provider.snapshot(for: .openAICompatible, openAIProfileID: profileID)
        var edited = profile
        edited.baseURL = "https://changed-later.invalid/v1"
        edited.modelName = "changed-model"
        #expect(settings.updateProviderProfile(edited))
        let transformer = await snapshot.transformer(instruction: "fixture")
        let output = try await transformer.transform("fixture", instruction: "fixture")
        #expect(output == "profile-snapshot.invalid profile-model-v1")

        #expect(throws: TranslationError.missingProviderProfile) {
            _ = try provider.openAICompatibleConfiguration(for: missingID)
        }
        let injectedProvider = AppSettingsTransformerProvider(
            settings: settings,
            keychainStore: store,
            session: session,
            environment: debugEnv,
            openAICompatibleTransformer: FakeTextTransformer(.success("should not run"))
        )
        let missingSnapshot = injectedProvider.snapshot(for: .openAICompatible, openAIProfileID: missingID)
        let missingTransformer = await missingSnapshot.transformer(instruction: "fixture")
        await #expect(throws: TranslationError.missingProviderProfile) {
            _ = try await missingTransformer.transform("fixture", instruction: "fixture")
        }
        #expect(
            userMessage(for: TranslationError.missingProviderProfile)
                == "This workflow's provider profile is missing. Choose another in Settings."
        )
    }

    private func fixtureSettings() -> AppSettings {
        let defaults = TestDefaults(suiteName: testDomainName("SyrupReviewTests"))!
        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.showRecordingCue = false
        settings.playSounds = false
        return settings
    }
}

@MainActor private final class ConnectionTestGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var startedWaiter: CheckedContinuation<Void, Never>?
    func wait() async {
        await withCheckedContinuation {
            continuation = $0
            startedWaiter?.resume()
            startedWaiter = nil
        }
    }
    func waitUntilStarted() async {
        if continuation != nil { return }
        await withCheckedContinuation { startedWaiter = $0 }
    }
    func resume() { continuation?.resume(); continuation = nil }
}

private final class SnapshotURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let text = "\(request.url!.host!) \(body?["model"] as? String ?? "missing")"
        let response = try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant", "content": text]]]])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
