import Foundation

struct ProviderProfile: Identifiable, Equatable, Sendable, Codable {
    let id: UUID
    var name: String
    var baseURL: String
    var modelName: String

    static let untitledName = "Untitled profile"

    init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        modelName: String
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.modelName = modelName
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.untitledName : trimmed
    }
}

struct OpenAIEndpoint: Equatable, Sendable {
    let profileID: UUID?
    let baseURL: String
    let modelName: String

    var account: KeychainStore.Account {
        profileID.map(KeychainStore.Account.profile) ?? .defaultServer
    }

    /// Validates an OpenAI-compatible endpoint URL for portable configuration transfer:
    /// requires a trimmed `http` or `https` scheme, a non-empty host, and rejects
    /// credentials (`user`/`password`), query strings, fragments, and invalid characters.
    static func isValidEndpointURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed, encodingInvalidCharacters: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.url?.host(),
              host.isEmpty == false,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil
        else {
            return false
        }
        return true
    }
}

struct ProviderProfileList: Equatable, Sendable, Codable {
    static let currentVersion = 1
    static let maximumProfiles = 100

    let version: Int
    private(set) var profiles: [ProviderProfile]

    init(profiles: [ProviderProfile] = []) {
        self.version = Self.currentVersion
        self.profiles = Self.deduplicated(profiles)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        let decodedProfiles = try container.decode([ProviderProfile].self, forKey: .profiles)
        profiles = Self.deduplicated(decodedProfiles)
    }

    func profile(id: UUID) -> ProviderProfile? {
        profiles.first { $0.id == id }
    }

    func uniqueName(basedOn base: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = trimmed.isEmpty ? ProviderProfile.untitledName : trimmed
        let existing = Set(profiles.map { $0.displayName.lowercased() })
        if existing.contains(root.lowercased()) == false {
            return root
        }
        var suffix = 2
        while existing.contains("\(root) \(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(root) \(suffix)"
    }

    @discardableResult
    mutating func add(_ profile: ProviderProfile) -> Bool {
        guard profiles.count < Self.maximumProfiles,
              profiles.contains(where: { $0.id == profile.id }) == false
        else {
            return false
        }
        profiles.append(profile)
        return true
    }

    @discardableResult
    mutating func update(_ profile: ProviderProfile) -> Bool {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else {
            return false
        }
        profiles[index] = profile
        return true
    }

    @discardableResult
    mutating func remove(id: UUID) -> Bool {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            return false
        }
        profiles.remove(at: index)
        return true
    }

    /// `profileID == nil` returns the default server endpoint.
    /// Known `profileID` returns that profile's endpoint.
    /// Unknown `profileID` returns `nil` so callers fail closed.
    func endpoint(
        for profileID: UUID?,
        defaultBaseURL: String,
        defaultModelName: String
    ) -> OpenAIEndpoint? {
        guard let profileID else {
            return OpenAIEndpoint(
                profileID: nil,
                baseURL: defaultBaseURL,
                modelName: defaultModelName
            )
        }
        guard let profile = profile(id: profileID) else {
            return nil
        }
        return OpenAIEndpoint(
            profileID: profile.id,
            baseURL: profile.baseURL,
            modelName: profile.modelName
        )
    }

    private static func deduplicated(_ profiles: [ProviderProfile]) -> [ProviderProfile] {
        var seen: Set<UUID> = []
        return profiles.filter { seen.insert($0.id).inserted }
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case profiles
    }
}

/// One-click starter endpoint for adding a named OpenAI-compatible provider profile.
/// Presets carry only public base URLs and default model names — never credentials.
struct ProviderProfilePreset: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let baseURL: String
    let modelName: String

    static let builtIn: [ProviderProfilePreset] = [
        ProviderProfilePreset(
            id: "groq",
            name: "Groq",
            baseURL: "https://api.groq.com/openai/v1",
            modelName: "llama-3.3-70b-versatile"
        ),
        ProviderProfilePreset(
            id: "cerebras",
            name: "Cerebras",
            baseURL: "https://api.cerebras.ai/v1",
            modelName: "gpt-oss-120b"
        ),
        ProviderProfilePreset(
            id: "openrouter",
            name: "OpenRouter",
            baseURL: "https://openrouter.ai/api/v1",
            modelName: "openai/gpt-4o-mini"
        ),
        ProviderProfilePreset(
            id: "gemini",
            name: "Google Gemini",
            baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            modelName: "gemini-2.5-flash"
        ),
        ProviderProfilePreset(
            id: "ollama",
            name: "Ollama",
            baseURL: "http://127.0.0.1:11434/v1",
            modelName: "llama3.2"
        ),
        ProviderProfilePreset(
            id: "lm-studio",
            name: "LM Studio",
            baseURL: "http://127.0.0.1:1234/v1",
            modelName: "local-model"
        ),
    ]

    func makeProfile(existing: ProviderProfileList, id: UUID = UUID()) -> ProviderProfile {
        ProviderProfile(
            id: id,
            name: existing.uniqueName(basedOn: name),
            baseURL: baseURL,
            modelName: modelName
        )
    }
}
