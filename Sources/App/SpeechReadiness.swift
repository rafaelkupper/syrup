import Foundation

/// The downloadable speech model chosen for one run, plus the active-use reservation to release once
/// the run is done with that model.
@MainActor
final class SpeechModelSelection {
    static var empty: SpeechModelSelection { SpeechModelSelection(transcriber: nil, fallbackNotice: nil) }
    let transcriber: (any Transcriber)?
    let fallbackNotice: String?
    private var release: (@MainActor () -> Void)?

    init(transcriber: (any Transcriber)?, fallbackNotice: String?, release: (@MainActor () -> Void)? = nil) {
        self.transcriber = transcriber
        self.fallbackNotice = fallbackNotice
        self.release = release
    }

    func takeRelease() -> (@MainActor () -> Void)? {
        defer { release = nil }
        return release
    }
}

/// Keeps speech recognition ready for the workflows a person can start, and picks each run's model.
/// Ready means the dictation locale's assets and any downloadable model, for the active workflow and
/// every voice workflow bound to a shortcut or an app route. A run whose model is not ready uses
/// Apple's, and the first such run in a launch says so.
@MainActor
final class SpeechReadiness {
    private let settings: AppSettings
    private let assetManager: TranscriberAssetManager
    private let models: [SpeechEngine: InstalledSpeechModel]
    /// The locales last handed to the asset manager for bound workflows; an unchanged set is not prepared again.
    private var preparedLocaleIDs: Set<String> = []
    private var didShowFallbackNotice = false

    init(settings: AppSettings, assetManager: TranscriberAssetManager, models: [SpeechEngine: InstalledSpeechModel]) {
        self.settings = settings
        self.assetManager = assetManager
        self.models = models
    }

    /// At launch: replaces an active locale this Mac cannot transcribe, then prepares every bound workflow.
    func refreshDictationLocales() async {
        await settings.refreshActiveDictationLocale { [assetManager] localeID in
            await assetManager.refreshSupportedLocales(selecting: localeID)
        }
        assetManager.prepareSelectedLocale(settings.activeWorkflow.dictationLocaleID)
        prepareBoundWorkflows()
    }

    private func boundWorkflows() -> [Workflow] {
        settings.workflowList.workflows
            .filter { (HotkeyController.hasShortcut(forWorkflow: $0.id) || settings.workflowList.appRouting.values.contains($0.id)) && $0.input == .voice }
            + [settings.activeWorkflow]
    }

    /// Loads the downloadable models (unless unloaded while idle) and prepares the locales of the
    /// workflows a shortcut or app route can start, and of the active workflow.
    func prepareBoundWorkflows() {
        let bound = boundWorkflows()
        for engine in Set(bound.filter { $0.input == .voice }.map(\.speechEngine)) {
            models[engine]?.models.prepareIfDownloaded()
        }
        let required = Set(bound.map {
            TranscriberAssetManager.bcp47Identifier(for: Locale(identifier: $0.dictationLocaleID))
        })
        guard required != preparedLocaleIDs else { return }
        preparedLocaleIDs = required
        assetManager.prepareLocales(Array(required))
    }

    /// Explicitly reloads bound voice workflows' downloaded models, even if they were unloaded while idle.
    func warmBoundWorkflowsOnDemand() {
        for engine in Set(boundWorkflows().filter { $0.input == .voice }.map(\.speechEngine)) {
            models[engine]?.models.loadIfDownloaded()
        }
    }

    func unloadIdleModels(after interval: Duration) {
        for installed in models.values {
            installed.models.unloadIfIdle(after: interval)
        }
    }

    /// The run's model, or nil and a notice when the model is not ready, in which case it starts loading.
    func modelSelection(for configuration: RunConfiguration) -> SpeechModelSelection {
        guard let installed = models[configuration.speechEngine] else { return .empty }
        guard let notice = installed.models.state.fallbackNotice(modelName: configuration.speechEngine.displayName) else {
            return SpeechModelSelection(
                transcriber: installed.transcriber,
                fallbackNotice: nil,
                release: installed.models.reserveUse()
            )
        }
        installed.models.loadIfDownloaded()
        return SpeechModelSelection(transcriber: nil, fallbackNotice: notice)
    }

    /// The fallback notice to show for a finished transcription, only the first time in a launch.
    func fallbackNoticeToShow(_ notice: String?) -> String? {
        guard let notice, didShowFallbackNotice == false else { return nil }
        didShowFallbackNotice = true
        return notice
    }
}
