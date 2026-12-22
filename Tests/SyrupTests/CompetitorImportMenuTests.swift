import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Syrup

/// Superwhisper may keep its data in Documents, and macOS asks for permission as soon as an app looks
/// there. Syrup looks only when the user asks for a scan.
@MainActor
struct CompetitorImportMenuTests {
    @Test func openingHistoryOrGlossaryLooksForNoOtherApp() async throws {
        let home = URL(filePath: "/nonexistent/\(testDomainName("SyrupScanHome"))", directoryHint: .isDirectory)
        let files = RecordingFileManager()
        let starter = CompetitorImportStarter { CompetitorApp.detectInstalled(homeDirectory: home, fileManager: files) }
        let settings = makeTestSettings()
        settings.glossaryList = GlossaryList(terms: [GlossaryTerm(term: "Kubernetes")])
        let expired = DictationRecord(
            id: UUID(), finishedAt: Date(timeIntervalSince1970: 1_700_000_000), transcript: "old", output: nil,
            transformation: .custom(workflowName: "Tidy", instruction: "Tidy up"), outcome: .success
        )
        var clock = expired.finishedAt
        let history = HistoryStore(retentionDays: 1, now: { clock })
        history.append(expired)
        clock = .now
        let navigation = SettingsNavigation()

        // Opening History applies the age limit, and Glossary shows its list: both panes really appeared.
        open(HistorySettingsPane(
            state: .fixture(settings: settings, history: history), navigation: navigation, competitorImport: starter
        ))
        #expect(history.records.isEmpty)
        #expect(hasTable(open(
            GlossarySettingsView(settings: settings, navigation: navigation, competitorImport: starter)
                .environment(MishearingSuggestionModel(settings: settings, engine: UnusedProbe()))
        )))
        // Long enough for a scan to run, had one of the panes asked for it.
        try await Task.sleep(for: .milliseconds(300))
        #expect(starter.isScanning == false)
        #expect(starter.isShowingScan == false)
        #expect(files.paths.isEmpty)

        await starter.scanForInstalledApps()
        #expect(files.paths.contains(home.appending(path: "Documents/superwhisper/").path(percentEncoded: false)))
    }

    @Test func aScanOffersWhatItFound() async {
        let found = DetectedCompetitorApp(app: .wisprFlow, rootURL: URL(filePath: "/tmp/Wispr Flow"))
        let starter = CompetitorImportStarter { [found] }
        #expect(starter.isShowingScan == false)

        await starter.scanForInstalledApps()
        #expect(starter.foundApps == [found])
        #expect(starter.isShowingScan)
        #expect(starter.isScanning == false)
        #expect(CompetitorMigrationCopy.scanAlert(foundApps: 1).title == "Found 1 app to import from")
        #expect(CompetitorMigrationCopy.scanAlert(foundApps: 2).title == "Found 2 apps to import from")
        #expect(CompetitorMigrationCopy.scanAlert(foundApps: 0).title == "No supported apps found")
    }

    /// SwiftUI closes the panel before it reports the choice.
    @Test func theChosenAppOutlivesThePanel() {
        let starter = CompetitorImportStarter { [] }
        starter.choose(.typeless)
        #expect(starter.isChoosing)
        starter.isChoosing = false
        #expect(starter.appToChoose == .typeless)
    }

    /// Lays the pane out, which runs `onAppear`. A window would keep the main thread busy for most of a
    /// second while tests with short time limits run beside this one.
    @discardableResult
    private func open(_ pane: some View) -> NSView {
        let view = NSHostingView(rootView: pane)
        view.frame = NSRect(x: 0, y: 0, width: 760, height: 560)
        view.layoutSubtreeIfNeeded()
        return view
    }

    private func hasTable(_ view: NSView) -> Bool {
        view is NSTableView || view.subviews.contains(where: hasTable)
    }
}

/// The Glossary pane needs a voice check model, but opening the pane never runs a check.
private struct UnusedProbe: MishearingProbing {
    func probe(term: GlossaryTerm, localeIDs: [String], vocabulary: [String]) async throws -> MishearingProbeResult {
        throw CancellationError()
    }
}

/// Finds nothing and remembers where it was asked to look.
private final class RecordingFileManager: FileManager, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []

    var paths: [String] { lock.withLock { asked } }

    override func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
        lock.withLock { asked.append(path) }
        return false
    }
}
