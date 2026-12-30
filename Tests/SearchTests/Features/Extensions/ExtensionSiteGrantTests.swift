import AppKit
import WebKit
import XCTest
@testable import Search

@available(macOS 15.4, *)
@MainActor
final class ExtensionSiteGrantTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func fixture(_ patterns: [String], optional: Bool = false, permissions: [String] = []) async throws -> (URL, WKWebExtension) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("site-grants-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var manifest: [String: Any] = [
            "manifest_version": 3, "name": "Site grants", "version": "1",
            (optional ? "optional_host_permissions" : "host_permissions"): patterns,
        ]
        if !permissions.isEmpty { manifest["permissions"] = permissions }
        if !optional {
            manifest["content_scripts"] = [["matches": patterns.filter { !$0.hasPrefix("file:") }, "js": ["content.js"]]]
        }
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
        try Data("document.documentElement.dataset.injected = 'yes';".utf8).write(to: folder.appendingPathComponent("content.js"))
        return (folder, try await WKWebExtension(resourceBaseURL: folder))
    }

    func testNotificationsAndFontRequestsGoOnlyToTheGrantingApplication() async throws {
        let (folder, granted) = try await fixture([], optional: true, permissions: ["notifications", "fontSettings"])
        defer { try? FileManager.default.removeItem(at: folder) }
        let (plainFolder, plain) = try await fixture([], optional: true)
        defer { try? FileManager.default.removeItem(at: plainFolder) }
        let browser = testWindows.makeWindow(record: WindowRecord())
        registerForTest(browser)
        defer { browser.closeAll() }
        let other = isolatedWindows()
        let first = try XCTUnwrap(testExtensions.devices as? TestExtensionDevices)
        let second = try XCTUnwrap(other.pageServices.extensions.owner(for: Profile.personalID).devices as? TestExtensionDevices)
        first.fontFamilies = ["Example"]
        let send: [String: Any] = ["api": "notifications.create", "args": ["same", ["message": "ready"]]]
        let fonts = ["api": "fontSettings.getFontList"]
        let blocked = WKWebExtensionContext(for: plain)
        for request in [send, fonts] {
            let reply = try await ExtensionShims.answer(request, from: blocked, owner: testExtensions) as? [String: Any]
            XCTAssertNotNil(reply?["error"])
        }
        XCTAssertTrue(first.notices.isEmpty)

        let context = WKWebExtensionContext(for: granted)
        let reply = try await ExtensionShims.answer(send, from: context, owner: testExtensions) as? [String: Any]
        XCTAssertEqual(reply?["value"] as? String, "same")
        let id = context.uniqueIdentifier + ".same"
        let notice = ExtensionNotice(id: id, title: "Site grants", subtitle: "Site grants", body: "ready")
        XCTAssertEqual(first.notices, [id: notice])
        XCTAssertTrue(second.notices.isEmpty)
        let list = try await ExtensionShims.answer(fonts, from: context, owner: testExtensions) as? [String: Any]
        XCTAssertEqual(list?["value"] as? [[String: String]], [["fontId": "Example", "displayName": "Example"]])
        XCTAssertTrue(second.fontFamilies.isEmpty)

        await second.deliver(notice)
        _ = try await ExtensionShims.answer(["api": "notifications.clear", "args": ["same"]],
                                            from: context, owner: testExtensions)
        XCTAssertTrue(first.notices.isEmpty)
        XCTAssertEqual(second.notices, [id: notice])
    }

    func testWildcardRemovesCoveredGrantsWithoutChangingSiteAccess() async throws {
        let (folder, ext) = try await fixture([
            "https://*.example.com/*", "https://example.com/*", "https://news.example.com/*",
            "http://example.com/*", "https://other.example/*", "file:///*",
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = WKWebExtensionContext(for: ext)
        for pattern in ext.allRequestedMatchPatterns where !Extensions.withheld(pattern) {
            original.setPermissionStatus(.grantedExplicitly, for: pattern)
        }
        Extensions.fence(original)
        let compact = WKWebExtensionContext(for: ext)
        Extensions.grantSites(compact)
        Extensions.fence(compact)
        XCTAssertEqual(Set(compact.grantedPermissionMatchPatterns.keys.map(\.string)), [
            "https://*.example.com/*", "http://example.com/*", "https://other.example/*",
        ])
        for text in ["https://example.com/", "https://news.example.com/article", "https://deep.news.example.com/",
                     "http://example.com/", "http://news.example.com/", "https://other.example/",
                     "https://notexample.com/", "https://example.com.evil.invalid/", "https://unrelated.invalid/", "file:///tmp/example"] {
            let url = try XCTUnwrap(URL(string: text))
            XCTAssertEqual(compact.hasAccess(to: url), original.hasAccess(to: url), text)
        }
        let named = try WKWebExtension.MatchPattern(string: "https://news.example.com/*")
        XCTAssertTrue(compact.hasAccess(to: URL(string: "https://news.example.com/article")!))
        let browser = testWindows.makeWindow(record: WindowRecord())
        registerForTest(browser)
        defer { browser.closeAll() }
        testExtensions.clicked[compact.uniqueIdentifier] = Date()
        let reply = try await ExtensionShims.answer([
            "api": "permissions.afterClick", "args": [[], [named.string]],
        ], from: compact, owner: testExtensions) as? [String: Any]
        XCTAssertEqual(reply?["value"] as? Bool, true, "an existing wildcard grant must not ask again: \(String(describing: reply))")
        XCTAssertEqual(compact.grantedPermissionMatchPatterns.count, 3)
        testExtensions.clicked[compact.uniqueIdentifier] = Date()
        let refused = try await ExtensionShims.answer([
            "api": "permissions.afterClick", "args": [[], ["https://unrelated.invalid/*"]],
        ], from: compact, owner: testExtensions) as? [String: Any]
        XCTAssertNotNil(refused?["error"])
        XCTAssertFalse(compact.hasAccess(to: URL(string: "https://unrelated.invalid/")!))
        compact.setPermissionStatus(.deniedExplicitly, for: try WKWebExtension.MatchPattern(string: "https://*.news.example.com/*"))
        let previousAnswer = testExtensions.answerForTests
        testExtensions.answerForTests = false
        defer { testExtensions.answerForTests = previousAnswer }
        testExtensions.clicked[compact.uniqueIdentifier] = Date()
        let denied = try await ExtensionShims.answer([
            "api": "permissions.afterClick", "args": [[], [named.string]],
        ], from: compact, owner: testExtensions) as? [String: Any]
        XCTAssertEqual(denied?["value"] as? Bool, false, "a denied subdomain must not inherit approval")
        XCTAssertFalse(compact.hasAccess(to: URL(string: "https://news.example.com/article")!))
    }

    func testAfterClickRequestsSitesCoveredByOptionalWildcards() async throws {
        let (folder, ext) = try await fixture(["http://*/*", "https://*/*"], optional: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = WKWebExtensionContext(for: ext)
        let browser = testWindows.makeWindow(record: WindowRecord())
        registerForTest(browser)
        defer { browser.closeAll() }
        let previousAnswer = testExtensions.answerForTests
        testExtensions.answerForTests = true
        defer { testExtensions.answerForTests = previousAnswer }
        let origins = ["http://example.com/*", "http://*.example.com/*",
                       "https://example.com/*", "https://*.example.com/*"]
        testExtensions.clicked[context.uniqueIdentifier] = Date()
        let reply = try await ExtensionShims.answer([
            "api": "permissions.afterClick", "args": [[], origins],
        ], from: context, owner: testExtensions) as? [String: Any]
        XCTAssertEqual(reply?["value"] as? Bool, true, String(describing: reply))
        for text in ["http://example.com/", "https://sub.example.com/"] {
            XCTAssertTrue(context.hasAccess(to: try XCTUnwrap(URL(string: text))), text)
        }
        XCTAssertFalse(context.hasAccess(to: try XCTUnwrap(URL(string: "https://unrelated.invalid/"))))
        XCTAssertFalse(context.grantedPermissionMatchPatterns.keys.contains { $0.matchesAllHosts })
    }

    func testAfterClickWildcardRequestsRespectManifestAndConsent() async throws {
        let (folder, ext) = try await fixture(["https://*.example.com/*"], optional: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = WKWebExtensionContext(for: ext)
        let browser = testWindows.makeWindow(record: WindowRecord())
        registerForTest(browser)
        defer { browser.closeAll() }
        let previousAnswer = testExtensions.answerForTests
        testExtensions.answerForTests = true
        defer { testExtensions.answerForTests = previousAnswer }
        for origin in ["http://example.com/*", "https://unrelated.invalid/*", "https://*/*"] {
            testExtensions.clicked[context.uniqueIdentifier] = Date()
            let reply = try await ExtensionShims.answer([
                "api": "permissions.afterClick", "args": [[], [origin]],
            ], from: context, owner: testExtensions) as? [String: Any]
            XCTAssertNotNil(reply?["error"], origin)
        }
        let origins = ["https://news.example.com/*"]
        testExtensions.clicked[context.uniqueIdentifier] = nil
        let withoutClick = try await ExtensionShims.answer([
            "api": "permissions.afterClick", "args": [[], origins],
        ], from: context, owner: testExtensions) as? [String: Any]
        XCTAssertNotNil(withoutClick?["error"])
        testExtensions.answerForTests = false
        testExtensions.clicked[context.uniqueIdentifier] = Date()
        let denied = try await ExtensionShims.answer([
            "api": "permissions.afterClick", "args": [[], origins],
        ], from: context, owner: testExtensions) as? [String: Any]
        XCTAssertEqual(denied?["value"] as? Bool, false, String(describing: denied))
        XCTAssertTrue(context.grantedPermissionMatchPatterns.isEmpty)
    }

    func testAllHostsConfirmationRequiresPendingRequestAndApproval() async throws {
        let pattern = "https://*/*"
        let (folder, ext) = try await fixture([pattern], optional: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = WKWebExtensionContext(for: ext)
        let browser = testWindows.makeWindow(record: WindowRecord())
        registerForTest(browser)
        defer { browser.closeAll() }
        let owner = testExtensions
        let previousAnswer = owner.answerForTests
        defer { owner.answerForTests = previousAnswer }
        func confirm() async throws -> [String: Any]? {
            try await ExtensionShims.answer([
                "api": "permissions.confirmAllHosts", "args": [[], [pattern]],
            ], from: context, owner: owner) as? [String: Any]
        }

        let previousTouch = testExtensions.pageTouched
        defer { testExtensions.pageTouched = previousTouch }
        testExtensions.pageTouched = Date()
        let unexpected = try await confirm()
        XCTAssertNotNil(unexpected?["error"])
        // A mark left from longer ago than a click's 10 s is no request.
        context.hasRequestedOptionalAccessToAllHosts = true
        testExtensions.pageTouched = Date(timeIntervalSinceNow: -11)
        let stale = try await confirm()
        XCTAssertNotNil(stale?["error"])
        XCTAssertFalse(context.hasRequestedOptionalAccessToAllHosts, "a stale mark is cleared")
        context.hasRequestedOptionalAccessToAllHosts = true
        testExtensions.pageTouched = Date()
        owner.answerForTests = false
        let declined = try await confirm()
        XCTAssertEqual(declined?["value"] as? Bool, false)
        XCTAssertFalse(context.hasAccessToAllHosts)

        context.hasRequestedOptionalAccessToAllHosts = true
        testExtensions.pageTouched = Date()
        owner.answerForTests = true
        let approved = try await confirm()
        XCTAssertEqual(approved?["value"] as? Bool, true)
        XCTAssertTrue(context.hasAccess(to: try XCTUnwrap(URL(string: "https://example.com/article"))))
        XCTAssertFalse(context.hasAccess(to: try XCTUnwrap(URL(string: "http://example.com/article"))))
    }

    func testDifferentPathsAndSchemesAreKept() async throws {
        let patterns = ["https://*.example.com/one/*", "https://example.com/two/*", "http://example.com/one/*"]
        let (folder, ext) = try await fixture(patterns)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = WKWebExtensionContext(for: ext)
        Extensions.grantSites(context)
        XCTAssertEqual(Set(context.grantedPermissionMatchPatterns.keys.map(\.string)), Set(patterns))
    }

    func testContentStillInjectsOnlyOnAllowedSites() async throws {
        _ = NSApplication.shared
        let (folder, ext) = try await fixture(["https://*.example.com/*", "https://example.com/*"])
        defer { try? FileManager.default.removeItem(at: folder) }
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        let context = WKWebExtensionContext(for: ext)
        Extensions.grantSites(context)
        Extensions.fence(context)
        context.hasAccessToPrivateData = true
        try controller.load(context)
        defer { try? controller.unload(context) }
        for host in ["example.com", "sub.example.com", "example.com.evil.invalid"] {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.webExtensionController = controller
            let web = WKWebView(frame: .zero, configuration: config)
            web.loadHTMLString("<html><body>fixture</body></html>", baseURL: URL(string: "https://\(host)/"))
            for _ in 0..<100 {
                if !web.isLoading, (try? await web.evaluateJavaScript("document.readyState")) as? String == "complete" { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let injected = try await web.evaluateJavaScript("document.documentElement.dataset.injected || ''") as? String
            XCTAssertEqual(injected, host.hasSuffix(".invalid") ? "" : "yes", host)
            web.stopLoading()
        }
    }
}
