import Foundation

struct RetryTarget: Identifiable, Equatable, Hashable, Sendable {
    let provider: TranslationProvider
    let openAIProfileID: UUID?
    let label: String

    var id: String {
        if let openAIProfileID {
            return "\(provider.rawValue):\(openAIProfileID.uuidString)"
        }
        return provider.rawValue
    }
}

extension AppSettings {
    /// Providers to offer in pickers and retry menus. Claude Code is listed only when it is installed or
    /// something already uses it, so people without it never see a choice that cannot work.
    func offeredProviders(claudeInstalled: Bool? = nil) -> [TranslationProvider] {
        let offersClaude = isClaudeCodeOffered(claudeInstalled: claudeInstalled)
        return TranslationProvider.allCases.filter { $0 != .claudeCLI || offersClaude }
    }

    var isClaudeCodeOffered: Bool { isClaudeCodeOffered(claudeInstalled: nil) }

    /// `claudeInstalled` is for tests; nil looks on disk.
    func isClaudeCodeOffered(claudeInstalled: Bool?) -> Bool {
        translationProvider == .claudeCLI
            || workflowList.workflows.contains { $0.translationProvider == .claudeCLI }
            || claudeInstalled ?? ClaudeCLIConfigurationResolver.isInstalled(configuredPath: claudePath)
    }

    func canRetryWithOriginalProvider(for record: DictationRecord) -> Bool {
        record.canRetryWithOriginalProvider(in: providerProfileList)
    }

    /// Alternative providers and named profiles to offer when retrying a failed record,
    /// excluding the exact `(provider, openAIProfileID)` pair that failed.
    func retryTargets(
        for record: DictationRecord,
        claudeInstalled: Bool? = nil
    ) -> [RetryTarget] {
        let hasProfiles = providerProfileList.profiles.isEmpty == false
        var targets: [RetryTarget] = []
        for provider in offeredProviders(claudeInstalled: claudeInstalled) {
            if record.provider == provider && record.openAIProfileID == nil {
                continue
            }
            let label = provider == .openAICompatible && hasProfiles
                ? "\(provider.displayName) (Default)"
                : provider.displayName
            targets.append(RetryTarget(provider: provider, openAIProfileID: nil, label: label))
        }
        for profile in providerProfileList.profiles {
            if record.provider == .openAICompatible && record.openAIProfileID == profile.id {
                continue
            }
            targets.append(RetryTarget(
                provider: .openAICompatible,
                openAIProfileID: profile.id,
                label: profile.displayName
            ))
        }
        return targets
    }
}
