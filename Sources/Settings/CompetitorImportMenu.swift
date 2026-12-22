import SwiftUI
import UniformTypeIdentifiers

/// Where an import from another dictation app starts: with a folder or file the user chooses, or with
/// a scan the user asks for. Nothing looks for those apps before that, because one of them may keep
/// its data in Documents, and macOS asks for permission as soon as Syrup looks there.
@MainActor
@Observable
final class CompetitorImportStarter {
    typealias Scan = @Sendable () -> [DetectedCompetitorApp]

    var isChoosing = false
    /// Whose folder or file is being chosen. Separate from `isChoosing`, which SwiftUI clears before it
    /// reports the choice.
    private(set) var appToChoose: CompetitorApp?
    var isShowingScan = false
    private(set) var foundApps: [DetectedCompetitorApp] = []
    private(set) var isScanning = false

    @ObservationIgnored private let scan: Scan

    init(scan: @escaping Scan = { CompetitorApp.detectInstalled() }) {
        self.scan = scan
    }

    func choose(_ app: CompetitorApp) {
        appToChoose = app
        isChoosing = true
    }

    func scanForInstalledApps() async {
        guard isScanning == false else { return }
        isScanning = true
        foundApps = await Task.detached(priority: .userInitiated, operation: scan).value
        isScanning = false
        isShowingScan = true
    }
}

struct CompetitorImportMenuItems: View {
    let starter: CompetitorImportStarter
    let chooseTitle: String

    var body: some View {
        Button("Scan for Installed Apps…") {
            Task { await starter.scanForInstalledApps() }
        }
        Section(chooseTitle) {
            ForEach(CompetitorApp.allCases) { app in
                Button("\(app.displayName)…") {
                    starter.choose(app)
                }
            }
        }
    }
}

extension View {
    /// Shows what the menu items start, then calls `onPick` with the app and the place to read. The
    /// place is nil when the chosen one could not be opened.
    func competitorImportDialogs(
        _ starter: CompetitorImportStarter,
        allowedContentTypes: [UTType],
        onPick: @escaping (CompetitorApp, URL?) -> Void
    ) -> some View {
        modifier(CompetitorImportDialogs(starter: starter, allowedContentTypes: allowedContentTypes, onPick: onPick))
    }
}

private struct CompetitorImportDialogs: ViewModifier {
    @Bindable var starter: CompetitorImportStarter
    let allowedContentTypes: [UTType]
    let onPick: (CompetitorApp, URL?) -> Void

    func body(content: Content) -> some View {
        let scanAlert = CompetitorMigrationCopy.scanAlert(foundApps: starter.foundApps.count)
        content
            .fileImporter(isPresented: $starter.isChoosing, allowedContentTypes: allowedContentTypes) { result in
                guard let app = starter.appToChoose else { return }
                switch result {
                case .success(let url):
                    onPick(app, url)
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled {
                        onPick(app, nil)
                    }
                }
            }
            .alert(scanAlert.title, isPresented: $starter.isShowingScan) {
                ForEach(starter.foundApps) { found in
                    Button("Import from \(found.app.displayName)") {
                        onPick(found.app, found.rootURL)
                    }
                }
                Button(starter.foundApps.isEmpty ? "OK" : "Cancel", role: .cancel) {}
            } message: {
                Text(scanAlert.message)
            }
    }
}
