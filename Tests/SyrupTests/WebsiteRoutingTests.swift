import ApplicationServices
import Foundation
import Synchronization
import Testing
@testable import Syrup

@MainActor
struct WebsiteRoutingTests {
    @Test func patternNormalizationCanonicalizesDomainsPathsAndRejectsUnsafeSchemes() {
        #expect(WebsiteRoutePattern.normalize("https://www.Mail.Google.com/Mail/u/0/?tab=rm#inbox") == "mail.google.com/mail/u/0")
        #expect(WebsiteRoutePattern.normalize("http://GitHub.com:443/Acme/") == "github.com/acme")
        #expect(WebsiteRoutePattern.normalize("*.linear.app") == "linear.app")
        #expect(WebsiteRoutePattern.normalize("localhost:3000/app") == "localhost/app")
        #expect(WebsiteRoutePattern.normalize("docs.example.org.") == "docs.example.org")

        // Unsafe schemes, userinfo, whitespace, or non-host input are rejected.
        #expect(WebsiteRoutePattern.normalize("") == nil)
        #expect(WebsiteRoutePattern.normalize("   ") == nil)
        #expect(WebsiteRoutePattern.normalize("file:///etc/passwd") == nil)
        #expect(WebsiteRoutePattern.normalize("javascript:alert(1)") == nil)
        #expect(WebsiteRoutePattern.normalize("chrome://settings") == nil)
        #expect(WebsiteRoutePattern.normalize("about:blank") == nil)
        #expect(WebsiteRoutePattern.normalize("user@example.com") == nil)
        #expect(WebsiteRoutePattern.normalize("not a domain") == nil)
        #expect(WebsiteRoutePattern.normalize("singlelabel") == nil)
        #expect(WebsiteRoutePattern.normalize("bad..example.com") == nil)
        #expect(WebsiteRoutePattern.normalize("bad_host!.example.com") == nil)
        #expect(WebsiteRoutePattern.normalize("my-valid-host.example.com") == "my-valid-host.example.com")
        // Active browser URLs never accept wildcard prefixes.
        #expect(WebsiteRoutePattern.parseActiveURL("*.linear.app") == nil)
    }

    @Test func matchingHandlesSubdomainsPathBoundariesAndSpecificityRanking() {
        let generalID = UUID()
        let subdomainID = UUID()
        let orgPathID = UUID()
        let routes: [String: UUID] = [
            "github.com": generalID,
            "docs.github.com": subdomainID,
            "github.com/acme": orgPathID,
        ]

        // Exact host & subdomain match.
        #expect(WebsiteRoutePattern.bestMatchingWorkflowID(for: "https://github.com/other", in: routes) == generalID)
        #expect(WebsiteRoutePattern.bestMatchingWorkflowID(for: "https://gist.github.com/foo", in: routes) == generalID)
        #expect(WebsiteRoutePattern.bestMatchingWorkflowID(for: "https://docs.github.com/en/actions", in: routes) == subdomainID)

        // Path prefix beats host-only and respects segment boundaries (/acmecorp must NOT match /acme).
        #expect(WebsiteRoutePattern.bestMatchingWorkflowID(for: "https://github.com/acme", in: routes) == orgPathID)
        #expect(WebsiteRoutePattern.bestMatchingWorkflowID(for: "https://github.com/acme/syrup/pull/1", in: routes) == orgPathID)
        #expect(WebsiteRoutePattern.bestMatchingWorkflowID(for: "https://github.com/acmecorp/repo", in: routes) == generalID)

        // Non-matching domain and non-web schemes return nil.
        #expect(WebsiteRoutePattern.bestMatchingWorkflowID(for: "https://notgithub.com/acme", in: routes) == nil)
        #expect(WebsiteRoutePattern.bestMatchingWorkflowID(for: "file:///github.com/acme", in: routes) == nil)
        #expect(WebsiteRoutePattern.bestMatchingWorkflowID(for: "chrome://extensions", in: routes) == nil)

        // MatchRank enforces strict weak ordering (irreflexivity + deterministic tie-breaking).
        let rankA = WebsiteRoutePattern.MatchRank(pathLength: 5, hostLength: 10, isExactHost: true, pattern: "a.example.com/path")
        let rankB = WebsiteRoutePattern.MatchRank(pathLength: 5, hostLength: 10, isExactHost: true, pattern: "b.example.com/path")
        #expect((rankA < rankA) == false)
        #expect(rankB < rankA)
    }

    @Test func workflowListPrecedencePlacesWebsiteAboveAppAboveCategoryAboveDefault() {
        let defaultWF = Workflow(id: UUID(), name: "Default", kind: .transcribeOnly(cleanup: true), dictationLocaleID: "en-US", translationProvider: nil)
        let browserCatWF = Workflow(id: UUID(), name: "Browser Cat", kind: .transcribeOnly(cleanup: true), dictationLocaleID: "en-US", translationProvider: nil)
        let safariWF = Workflow(id: UUID(), name: "Safari App", kind: .transcribeOnly(cleanup: true), dictationLocaleID: "en-US", translationProvider: nil)
        let gmailWF = Workflow(id: UUID(), name: "Gmail", kind: .transcribeOnly(cleanup: true), dictationLocaleID: "en-US", translationProvider: nil)

        var list = WorkflowList(workflows: [defaultWF, browserCatWF, safariWF, gmailWF], activeWorkflowID: defaultWF.id)
        list.routeCategory(.browsers, to: browserCatWF.id)
        list.routeApplication("com.apple.Safari", to: safariWF.id)
        #expect(list.routeWebsite("https://mail.google.com/", to: gmailWF.id) == "mail.google.com")
        #expect(list.hasAnyRouting == true)
        #expect(list.isRouted(workflowID: gmailWF.id) == true)
        #expect(list.routedWebsites(for: gmailWF.id) == ["mail.google.com"])

        // 1. Website route wins over Safari exact app route and Browsers category.
        #expect(list.routedWorkflowID(for: "com.apple.Safari", websiteURL: "https://mail.google.com/mail/u/0/") == gmailWF.id)
        // 2. Non-matching website in Safari falls back to Safari exact app route.
        #expect(list.routedWorkflowID(for: "com.apple.Safari", websiteURL: "https://example.com") == safariWF.id)
        // 3. Matching website in Chrome wins over Browsers category.
        #expect(list.routedWorkflowID(for: "com.google.Chrome", websiteURL: "https://mail.google.com") == gmailWF.id)
        // 4. Non-matching website in Chrome falls back to Browsers category.
        #expect(list.routedWorkflowID(for: "com.google.Chrome", websiteURL: "https://news.ycombinator.com") == browserCatWF.id)
        // 5. Website route is never applied to a non-browser app even if a URL were passed.
        #expect(list.routedWorkflowID(for: "com.apple.Notes", websiteURL: "https://mail.google.com") == nil)

        // Deleting routed workflow prunes its website routes cleanly.
        list.deleteWorkflow(id: gmailWF.id)
        #expect(list.websiteRouting.isEmpty)
        #expect(list.routedWorkflowID(for: "com.apple.Safari", websiteURL: "https://mail.google.com") == safariWF.id)
    }

    @Test func portableConfigurationUsesSchema5OnlyWhenWebsiteRoutingIsPresent() throws {
        let settings = makeTestSettings()
        let baseConfig = try settings.portableConfiguration()
        #expect(baseConfig.schemaVersion == 1)
        let baseData = try ConfigurationCodec.encode(baseConfig)
        let baseObj = try #require(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        let baseWL = try #require(baseObj["workflowList"] as? [String: Any])
        #expect(baseWL["websiteRouting"] == nil)

        // Adding a website route promotes export to Schema 5 and round-trips cleanly.
        settings.workflowList.routeWebsite("linear.app", to: settings.activeWorkflow.id)
        let schema5Config = try settings.portableConfiguration()
        #expect(schema5Config.schemaVersion == 5)
        let encoded = try ConfigurationCodec.encode(schema5Config)
        let decoded = try ConfigurationCodec.decode(encoded)
        #expect(decoded.schemaVersion == 5)
        #expect(decoded.workflowList.websiteRouting == ["linear.app": settings.activeWorkflow.id])

        // websiteRouting on schema 4 is rejected cleanly.
        var downgradedObj = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        downgradedObj["schemaVersion"] = 4
        let downgradedData = try JSONSerialization.data(withJSONObject: downgradedObj)
        #expect(throws: ConfigurationCodecError.invalidDocument) {
            _ = try ConfigurationCodec.decode(downgradedData)
        }
    }

    @Test func appStateQueriesBrowserURLOnlyForBrowsersWhenWebsiteRoutesExist() async {
        let settings = makeTestSettings()
        let mailWF = Workflow(id: UUID(), name: "Mail", kind: .transcribeOnly(cleanup: true), dictationLocaleID: "en-US", translationProvider: nil)
        settings.workflowList.append(mailWF, activate: false)
        let defaultID = settings.activeWorkflow.id

        let urlQueries = Mutex<[pid_t]>([])
        var frontApp: (bundleID: String?, processID: pid_t?) = ("com.apple.Safari", 101)
        let state = AppState.fixture(
            settings: settings,
            transcriber: FakeTranscriber(.suspended),
            frontmostApplication: { includeBundle in
                (includeBundle ? frontApp.bundleID : nil, frontApp.processID)
            },
            frontmostBrowserURL: { pid in
                urlQueries.withLock { $0.append(pid) }
                return "https://mail.google.com/mail/u/0/"
            }
        )
        /// Starts a run, waits until it knows its workflow, and ends it.
        func workflowOfRun(shortcutFor workflowID: UUID? = nil) async -> UUID? {
            state.triggerPressed(workflowID: workflowID)
            await eventually { state.activeRun.map { $0.pendingWebsiteRoute == nil } ?? true }
            let id = state.activeRun?.configuration.workflowID
            state.cancelRequested()
            await state.waitForPendingWork()
            return id
        }

        // No website routes -> never queries browser URL.
        #expect(await workflowOfRun() == defaultID)
        #expect(urlQueries.withLock { $0 }.isEmpty)

        // Add website route -> Safari queries browser URL and routes to Mail.
        settings.workflowList.routeWebsite("mail.google.com", to: mailWF.id)
        #expect(await workflowOfRun() == mailWF.id)
        #expect(urlQueries.withLock { $0 } == [101])

        // Dedicated workflow shortcut bypasses URL probing.
        #expect(await workflowOfRun(shortcutFor: defaultID) == defaultID)
        #expect(urlQueries.withLock { $0 } == [101])

        // Non-browser app bypasses URL probing.
        frontApp = ("com.apple.Notes", 202)
        #expect(await workflowOfRun() == defaultID)
        #expect(urlQueries.withLock { $0 } == [101])
    }

    @Test func browserURLReaderExtractsFromWebAreaAndToolbarAddressBar() {
        let app = AXUIElementCreateApplication(1)
        let window = AXUIElementCreateApplication(2)
        let toolbar = AXUIElementCreateApplication(3)
        let addressField = AXUIElementCreateApplication(4)
        let webArea = AXUIElementCreateApplication(5)

        // 1. Direct AXWebArea AXURL (Safari / WebKit path).
        let webAreaURL = BrowserURLReader.extractURL(from: app) { attr, element in
            let name = attr as String
            if CFEqual(element, app), name == (kAXFocusedWindowAttribute as String) {
                return window
            }
            if CFEqual(element, window), name == (kAXChildrenAttribute as String) {
                return [webArea] as CFArray
            }
            if CFEqual(element, webArea), name == (kAXRoleAttribute as String) {
                return "AXWebArea" as CFString
            }
            if CFEqual(element, webArea), name == (kAXURLAttribute as String) {
                return URL(string: "https://docs.swift.org/swift-book/")! as CFURL
            }
            return nil
        }
        #expect(webAreaURL == "https://docs.swift.org/swift-book/")

        // 2. Toolbar address bar fallback (Chrome / Arc / Firefox path).
        let toolbarURL = BrowserURLReader.extractURL(from: app) { attr, element in
            let name = attr as String
            if CFEqual(element, app), name == (kAXFocusedWindowAttribute as String) {
                return window
            }
            if CFEqual(element, window), name == (kAXChildrenAttribute as String) {
                return [toolbar] as CFArray
            }
            if CFEqual(element, toolbar), name == (kAXRoleAttribute as String) {
                return kAXToolbarRole as CFString
            }
            if CFEqual(element, toolbar), name == (kAXChildrenAttribute as String) {
                return [addressField] as CFArray
            }
            if CFEqual(element, addressField), name == (kAXRoleAttribute as String) {
                return kAXTextFieldRole as CFString
            }
            if CFEqual(element, addressField), name == (kAXDescriptionAttribute as String) {
                return "Address and search bar" as CFString
            }
            if CFEqual(element, addressField), name == (kAXValueAttribute as String) {
                return "github.com/acme/syrup" as CFString
            }
            return nil
        }
        #expect(toolbarURL == "github.com/acme/syrup")

        // 3. Untrusted liveURL returns nil immediately.
        #expect(BrowserURLReader.liveURL(for: 1, isTrusted: { false }) == nil)
    }

    /// The run stops waiting at its limit and cancels the lookup, which then leaves the browser alone.
    @Test(arguments: [0, 1, 3])
    func aCancelledLookupSendsNoFurtherReads(readsBeforeCancelling: Int) async {
        let reads = Mutex(0)
        let window = AXUIElementCreateApplication(2)
        let lookup = Task.detached { () -> String? in
            if readsBeforeCancelling == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            return BrowserURLReader.liveURL(for: 1, isTrusted: { true }) { attribute, _ in
                let count = reads.withLock { $0 += 1; return $0 }
                if count == readsBeforeCancelling { withUnsafeCurrentTask { $0?.cancel() } }
                // Windows inside windows, so a lookup that went on would have plenty left to read.
                switch attribute as String {
                case kAXFocusedWindowAttribute: return window
                case kAXChildrenAttribute: return [window, window] as CFArray
                default: return nil
                }
            }
        }
        #expect(await lookup.value == nil)
        #expect(reads.withLock { $0 } == readsBeforeCancelling)
    }

    @Test func routedWebsitesBadgeFormatsOneAndMultipleWebsites() {
        let wf = Workflow(id: UUID(), name: "Work", kind: .transcribeOnly(cleanup: true), dictationLocaleID: "en-US", translationProvider: nil)
        var list = WorkflowList(workflows: [wf])
        #expect(HomeStatus.routedWebsitesBadge(for: wf.id, in: list) == nil)

        list.routeWebsite("linear.app", to: wf.id)
        #expect(HomeStatus.routedWebsitesBadge(for: wf.id, in: list) == "linear.app")

        list.routeWebsite("github.com/acme", to: wf.id)
        #expect(HomeStatus.routedWebsitesBadge(for: wf.id, in: list) == "github.com/acme, +1")
    }
}
