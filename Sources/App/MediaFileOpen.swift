import AppKit
import Foundation
import UniformTypeIdentifiers

/// Classification of one `application(_:open:)` URL batch before doing any work.
enum IncomingURLBatch: Equatable, Sendable {
    case empty
    case deepLinks([URL])
    case file(URL)
    case rejected(MediaFileError)

    static func classify(_ urls: [URL]) -> IncomingURLBatch {
        guard urls.isEmpty == false else { return .empty }
        if urls.allSatisfy({ $0.scheme?.lowercased() == "syrup" }) {
            return .deepLinks(urls)
        }
        guard urls.count == 1, let single = urls.first else {
            return .rejected(.multipleOrMixedItems)
        }
        do {
            try MediaFileCatalog.validateLocalFileURL(single)
            return .file(single)
        } catch {
            return .rejected(error)
        }
    }
}

/// One transient Finder/LaunchServices file-open request held across cold launch.
enum PendingFileOpenRequest: Equatable, Sendable {
    case file(URL)
    case rejected(MediaFileError)
}

/// Content-free disclosure shown in the `Transcribe File` open panel.
/// Never exposes API keys, endpoint URLs, or file paths.
struct MediaFileOpenPanelContext: Equatable, Sendable {
    let workflowName: String
    let omitsSelectionContext: Bool
    let providerDisplayName: String?
    let message: String

    static func make(workflow: Workflow, provider: TranslationProvider) -> MediaFileOpenPanelContext {
        let isTransforming = workflow.kind.isTranscribeOnly == false
        let providerName = isTransforming ? provider.displayName : nil
        var sentences: [String] = [
            "Runs \(workflow.name) on a file up to 60 minutes long and copies the result to the clipboard.",
        ]
        if workflow.includeSelectionContext {
            sentences.append("Selected-text context is omitted for file transcription.")
        }
        if let providerName {
            sentences.append("The transcript is sent to \(providerName).")
        } else {
            sentences.append("Transcription stays on this Mac.")
        }
        return MediaFileOpenPanelContext(
            workflowName: workflow.name,
            omitsSelectionContext: workflow.includeSelectionContext,
            providerDisplayName: providerName,
            message: sentences.joined(separator: " ")
        )
    }
}

@MainActor
protocol MediaFileChoosing: AnyObject {
    func chooseFile(
        context: MediaFileOpenPanelContext,
        allowedContentTypes: [UTType],
        completion: @escaping @MainActor (URL?) -> Void
    )
    func cancel()
}

/// Production `NSOpenPanel` wrapper. Activates Syrup in `LSUIElement` mode before presenting,
/// allows a single non-package local media file, and invalidates late callbacks on cancel.
@MainActor
final class SystemMediaFileChooser: MediaFileChoosing {
    private let activateApp: @MainActor () -> Void
    private var activePanel: NSOpenPanel?
    private var activeToken: UUID?

    init(activateApp: @escaping @MainActor () -> Void = { NSApp.activate() }) {
        self.activateApp = activateApp
    }

    func chooseFile(
        context: MediaFileOpenPanelContext,
        allowedContentTypes: [UTType],
        completion: @escaping @MainActor (URL?) -> Void
    ) {
        cancel()

        let token = UUID()
        let panel = NSOpenPanel()
        panel.title = "Transcribe File"
        panel.prompt = "Transcribe"
        panel.message = context.message
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = allowedContentTypes

        activeToken = token
        activePanel = panel
        activateApp()

        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, self.activeToken == token else { return }
                self.activeToken = nil
                self.activePanel = nil
                completion(response == .OK ? panel.url : nil)
            }
        }
    }

    func cancel() {
        activeToken = nil
        let panel = activePanel
        activePanel = nil
        panel?.close()
    }
}

/// Coordinates Menu Bar `Transcribe File…` picker transactions and direct Finder `Open With`
/// routing on the main actor.
@MainActor
final class MediaFileOpenCoordinator {
    private let chooser: any MediaFileChoosing
    private var activeRequestID: UUID?

    init(chooser: any MediaFileChoosing) {
        self.chooser = chooser
    }

    func presentPicker(on state: AppState) {
        guard activeRequestID == nil, state.hasPendingFileOpenRequest == false else {
            return
        }
        guard state.canStartFileTranscription else {
            state.presentFileRejection(PipelineError.fileTranscriptionBusy)
            return
        }

        let workflow = state.settings.activeWorkflow
        guard workflow.input == .voice else {
            state.presentFileRejection(PipelineError.fileWorkflowRequiresVoice)
            return
        }

        let inputs = state.settings.runInputs(for: workflow)
        guard let configuration = RunConfigurationBuilder.fileTranscription(for: inputs) else {
            state.presentFileRejection(PipelineError.fileWorkflowRequiresVoice)
            return
        }

        let frozenSnapshot: TransformerSnapshot? = configuration.purpose.isTransformation
            ? state.providerSnapshot(for: configuration)
            : nil
        let context = MediaFileOpenPanelContext.make(workflow: workflow, provider: inputs.provider)

        let requestID = UUID()
        activeRequestID = requestID
        state.hasPendingFileOpenRequest = true

        chooser.chooseFile(
            context: context,
            allowedContentTypes: MediaFileCatalog.allowedContentTypes
        ) { [weak self, weak state] selectedURL in
            guard let self, self.activeRequestID == requestID else { return }
            self.activeRequestID = nil
            state?.hasPendingFileOpenRequest = false

            guard let selectedURL, let state else {
                // User cancelled the open panel: preserve all existing state, including errors.
                return
            }
            guard state.settings.activeWorkflow.id == workflow.id,
                  state.settings.activeWorkflow.input == .voice else {
                state.presentFileRejection(PipelineError.fileWorkflowChangedDuringSelection)
                return
            }
            state.startFileTranscription(
                url: selectedURL,
                approvedWorkflow: workflow,
                approvedProviderSnapshot: frozenSnapshot
            )
        }
    }

    /// Finder `Open With` and Dock/app-bundle drops start directly copy-only without an extra
    /// confirmation dialog.
    func handleIncomingOpen(_ request: PendingFileOpenRequest, on state: AppState) {
        switch request {
        case .rejected(let error):
            state.presentFileRejection(error)
        case .file(let url):
            _ = state.startFileTranscription(url: url)
        }
    }

    func cancelPendingUI(on state: AppState) {
        activeRequestID = nil
        state.hasPendingFileOpenRequest = false
        chooser.cancel()
    }
}
