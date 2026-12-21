import Foundation
import Synchronization
import Testing
@testable import Syrup

struct AppCategoryRoutingTests {
    @Test
    func allCategoriesAreDisjointHaveMetadataAndMatchRepresentativeAppsCaseInsensitively() {
        #expect(AppCategory.allCases == [.mail, .messaging, .coding, .terminal, .browsers, .notesAndDocs])
        #expect(AppCategory.allCases.map(\.id) == ["mail", "messaging", "coding", "terminal", "browsers", "notesAndDocs"])

        var seen: [String: AppCategory] = [:]
        for category in AppCategory.allCases {
            #expect(category.displayName.isEmpty == false)
            #expect(category.systemImage.isEmpty == false)
            #expect(category.exampleAppsSummary.isEmpty == false)
            #expect(category.bundleIDs.isEmpty == false)
            for bundleID in category.bundleIDs {
                #expect(bundleID == bundleID.lowercased(), "Bundle ID \(bundleID) must be canonical lowercase")
                #expect(seen[bundleID] == nil, "Duplicate bundle ID \(bundleID) in \(category) and \(String(describing: seen[bundleID]))")
                seen[bundleID] = category
            }
        }

        let representatives: [(String, AppCategory)] = [
            // Mail
            ("com.apple.mail", .mail),
            ("COM.MIMESTREAM.MIMESTREAM", .mail),
            ("com.readdle.SparkDesktop", .mail),
            ("org.mozilla.thunderbird", .mail),
            ("com.microsoft.Outlook", .mail),
            ("com.superhuman.electron", .mail),
            ("io.canarymail.CanaryMail", .mail),
            ("com.hey.app.desktop", .mail),
            ("com.fastmail.mac.Fastmail", .mail),
            ("it.bloop.airmail3", .mail),
            // Messaging
            ("com.apple.MobileSMS", .messaging),
            ("com.tinyspeck.slackmacgap", .messaging),
            ("com.hnc.Discord", .messaging),
            ("net.whatsapp.WhatsApp", .messaging),
            ("ru.keepcoder.Telegram", .messaging),
            ("org.whispersystems.signal-desktop", .messaging),
            ("com.microsoft.teams2", .messaging),
            ("org.zulip.zulip-electron", .messaging),
            ("im.riot.app", .messaging),
            ("com.automattic.beeper.desktop", .messaging),
            // Coding
            ("com.apple.dt.Xcode", .coding),
            ("com.microsoft.VSCode", .coding),
            ("com.microsoft.VSCodeInsiders", .coding),
            ("com.todesktop.230313mzl4w4u92", .coding),
            ("com.exafunction.windsurf", .coding),
            ("dev.zed.Zed", .coding),
            ("com.panic.Nova", .coding),
            ("com.sublimetext.4", .coding),
            ("com.jetbrains.intellij", .coding),
            ("com.jetbrains.WebStorm", .coding),
            ("com.jetbrains.pycharm", .coding),
            ("com.jetbrains.goland", .coding),
            ("com.jetbrains.CLion", .coding),
            ("com.jetbrains.rider", .coding),
            ("com.jetbrains.rustrover", .coding),
            ("com.google.android.studio", .coding),
            // Terminal
            ("com.apple.Terminal", .terminal),
            ("com.googlecode.iterm2", .terminal),
            ("com.mitchellh.ghostty", .terminal),
            ("dev.warp.Warp-Stable", .terminal),
            ("org.alacritty", .terminal),
            ("net.kovidgoyal.kitty", .terminal),
            ("com.github.wez.wezterm", .terminal),
            ("com.raphaelamorim.rio", .terminal),
            ("co.zeit.hyper", .terminal),
            // Browsers
            ("com.apple.Safari", .browsers),
            ("com.apple.SafariTechnologyPreview", .browsers),
            ("com.google.Chrome", .browsers),
            ("company.thebrowser.Browser", .browsers),
            ("org.mozilla.firefox", .browsers),
            ("com.brave.Browser", .browsers),
            ("com.microsoft.edgemac", .browsers),
            ("com.kagi.kagimacOS", .browsers),
            ("com.vivaldi.Vivaldi", .browsers),
            ("app.zen-browser.zen", .browsers),
            ("company.thebrowser.dia", .browsers),
            ("com.sigmaos.sigmaos.macos", .browsers),
            // Notes & Docs
            ("com.apple.Notes", .notesAndDocs),
            ("md.obsidian", .notesAndDocs),
            ("notion.id", .notesAndDocs),
            ("net.shinyfrog.bear", .notesAndDocs),
            ("com.lukilabs.lukiapp", .notesAndDocs),
            ("com.apple.iWork.Pages", .notesAndDocs),
            ("com.microsoft.Word", .notesAndDocs),
            ("com.ulyssesapp.mac", .notesAndDocs),
            ("pro.writer.mac", .notesAndDocs),
            ("com.linear", .notesAndDocs),
            ("com.electron.logseq", .notesAndDocs),
        ]

        for (bundleID, expected) in representatives {
            #expect(AppCategory.category(forBundleID: bundleID) == expected, "Expected \(bundleID) -> \(expected)")
            #expect(AppCategory.category(forBundleID: "  \(bundleID.uppercased())  ") == expected)
        }

        #expect(AppCategory.category(forBundleID: "") == nil)
        #expect(AppCategory.category(forBundleID: "   ") == nil)
        #expect(AppCategory.category(forBundleID: "com.example.UnknownApp") == nil)
    }

    @Test
    func workflowListPrecedencePruningReassignmentEncodingAndForwardCompatibility() throws {
        let defaultWF = Workflow(
            id: UUID(), name: "Default", kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )
        let mailWF = Workflow(
            id: UUID(), name: "Mail Flow", kind: .custom(instruction: "Draft email", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )
        let exactWF = Workflow(
            id: UUID(), name: "Apple Mail Special", kind: .custom(instruction: "Short reply", enforceOutputContract: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )

        var list = WorkflowList(
            workflows: [defaultWF, mailWF, exactWF],
            activeWorkflowID: defaultWF.id
        )

        // Empty categoryRouting is omitted when encoding so workflowListV3 stays byte-identical when unused.
        let emptyData = try JSONEncoder().encode(list)
        let emptyJSON = try #require(JSONSerialization.jsonObject(with: emptyData) as? [String: Any])
        #expect(emptyJSON["categoryRouting"] == nil)
        #expect(list.hasAnyRouting == false)
        #expect(list.routedWorkflowID(for: "com.apple.mail") == nil)

        // Category route resolves matching apps (case-insensitively) and falls back to nil for unmatched apps.
        list.routeCategory(.mail, to: mailWF.id)
        #expect(list.hasAnyRouting)
        #expect(list.isRouted(workflowID: mailWF.id))
        #expect(list.isRouted(workflowID: exactWF.id) == false)
        #expect(list.routedWorkflowID(for: "com.apple.mail") == mailWF.id)
        #expect(list.routedWorkflowID(for: "COM.MIMESTREAM.MIMESTREAM") == mailWF.id)
        #expect(list.routedWorkflowID(for: "com.apple.dt.Xcode") == nil)
        #expect(list.routedWorkflowID(for: nil) == nil)

        // Exact appRouting beats categoryRouting.
        list.routeApplication("com.apple.mail", to: exactWF.id)
        #expect(list.routedWorkflowID(for: "com.apple.mail") == exactWF.id)
        #expect(list.routedWorkflowID(for: "com.mimestream.Mimestream") == mailWF.id)

        // Reassigning a category moves it cleanly.
        list.routeCategory(.mail, to: exactWF.id)
        #expect(list.categoryRouting[.mail] == exactWF.id)
        #expect(list.routedWorkflowID(for: "com.mimestream.Mimestream") == exactWF.id)

        // Routing to an unknown workflow UUID is pruned by normalize().
        list.routeCategory(.coding, to: UUID())
        #expect(list.categoryRouting[.coding] == nil)

        // Non-empty categoryRouting encodes as JSON object keyed by rawValue and round-trips cleanly.
        list.routeCategory(.coding, to: mailWF.id)
        let encoded = try JSONEncoder().encode(list)
        let encodedJSON = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let rawCategories = try #require(encodedJSON["categoryRouting"] as? [String: String])
        #expect(rawCategories == [
            "mail": exactWF.id.uuidString,
            "coding": mailWF.id.uuidString,
        ])
        #expect(try JSONDecoder().decode(WorkflowList.self, from: encoded) == list)

        // Forward compatibility: unknown future category keys in stored workflowListV3 are ignored rather than failing decode.
        var futureJSON = encodedJSON
        var futureCategories = rawCategories
        futureCategories["designToolsFuture"] = mailWF.id.uuidString
        futureJSON["categoryRouting"] = futureCategories
        let futureData = try JSONSerialization.data(withJSONObject: futureJSON)
        let decodedFuture = try JSONDecoder().decode(WorkflowList.self, from: futureData)
        #expect(decodedFuture.categoryRouting == list.categoryRouting)

        // Deleting a workflow prunes both appRouting and categoryRouting entries pointing to it.
        list.deleteWorkflow(id: exactWF.id)
        #expect(list.appRouting["com.apple.mail"] == nil)
        #expect(list.categoryRouting[.mail] == nil)
        #expect(list.categoryRouting[.coding] == mailWF.id)
        #expect(list.routedWorkflowID(for: "com.apple.mail") == nil)
        #expect(list.routedWorkflowID(for: "com.apple.dt.Xcode") == mailWF.id)
    }

    @MainActor
    @Test
    func appStateSwitcherAndSpeechReadinessHonorCategoryRoutingAndExactPrecedence() async {
        let settings = makeTestSettings()
        let active = Workflow(
            id: UUID(), name: "Default", kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "pt-BR", translationProvider: nil
        )
        let coding = Workflow(
            id: UUID(), name: "Code", kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )
        let xcodeSpecial = Workflow(
            id: UUID(), name: "Xcode Only", kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "fr-FR", translationProvider: nil
        )
        settings.workflowList = WorkflowList(
            workflows: [active, coding, xcodeSpecial],
            activeWorkflowID: active.id,
            categoryRouting: [.coding: coding.id]
        )

        var requestedBundleFlags: [Bool] = []
        var frontmostBundle = "com.apple.dt.Xcode"
        let preparedLocales = Mutex<[String]>([])
        let switcher = CategorySpyWorkflowSwitcher()
        let state = AppState.fixture(
            settings: settings,
            transcriberAssetManager: TranscriberAssetManager(prepare: { localeID in
                preparedLocales.withLock { $0.append(localeID) }
                return .installed(localeID)
            }),
            workflowSwitcher: switcher,
            frontmostApplication: { includeBundleID in
                requestedBundleFlags.append(includeBundleID)
                return (includeBundleID ? frontmostBundle : nil, 42)
            }
        )

        // With categoryRouting only (appRouting empty), resolvedWorkflow reads bundleID and resolves coding workflow.
        #expect(state.resolvedWorkflow().workflow.id == coding.id)
        #expect(requestedBundleFlags == [true])

        // Explicit workflowID skips bundleID lookup and ignores category routing.
        #expect(state.resolvedWorkflow(workflowID: active.id).workflow.id == active.id)
        #expect(requestedBundleFlags == [true, false])

        // Workflow switcher HUD sees the category-routed workflow and displays its route note.
        state.toggleWorkflowSwitcher()
        #expect(switcher.presentations.last?.routeNote == "Dictate in this app stays on Code. This changes the default.")
        state.dismissWorkflowSwitcher()

        // Exact appRouting overrides categoryRouting for Xcode while VS Code stays on categoryRouting.
        settings.workflowList.routeApplication("com.apple.dt.Xcode", to: xcodeSpecial.id)
        #expect(state.resolvedWorkflow().workflow.id == xcodeSpecial.id)
        frontmostBundle = "com.microsoft.VSCode"
        #expect(state.resolvedWorkflow().workflow.id == coding.id)

        // SpeechReadiness prepares locales of category-routed voice workflows.
        settings.workflowList.routeApplication("com.apple.dt.Xcode", to: nil)
        preparedLocales.withLock { $0.removeAll() }
        state.refreshWorkflowHotkeys()
        #expect(await eventually {
            let locales = preparedLocales.withLock { $0 }
            return locales.contains("en-US") && locales.contains("pt-BR")
        })
    }

    @MainActor
    @Test
    func routedCategoriesBadgeFormatsZeroOneTwoAndManyInDeterministicOrder() {
        let first = Workflow(
            id: UUID(), name: "First", kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )
        let second = Workflow(
            id: UUID(), name: "Second", kind: .transcribeOnly(cleanup: true),
            dictationLocaleID: "en-US", translationProvider: nil
        )

        var list = WorkflowList(workflows: [first, second], activeWorkflowID: first.id)
        #expect(HomeStatus.routedCategoriesBadge(for: first.id, in: list) == nil)

        list.routeCategory(.terminal, to: first.id)
        #expect(HomeStatus.routedCategoriesBadge(for: first.id, in: list) == "Terminal")

        list.routeCategory(.mail, to: first.id)
        #expect(HomeStatus.routedCategoriesBadge(for: first.id, in: list) == "Mail, Terminal")

        list.routeCategory(.coding, to: first.id)
        #expect(HomeStatus.routedCategoriesBadge(for: first.id, in: list) == "Mail, +2")
        #expect(HomeStatus.routedCategoriesBadge(for: second.id, in: list) == nil)
    }
}

@MainActor
private final class CategorySpyWorkflowSwitcher: WorkflowSwitcherPresenting {
    private(set) var presentations: [WorkflowSwitcherState] = []

    func present(
        _ state: WorkflowSwitcherState,
        onResult: @escaping @MainActor (WorkflowSwitcherResult) -> Void
    ) -> Bool {
        presentations.append(state)
        return true
    }

    func dismiss() {}
}
