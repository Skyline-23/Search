import AppKit
import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class SiteDataReloadTests: WindowTestCase {
    private var sessions: WebsiteSessions { testWindows.pageServices.sessions }

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testDomainAndShortcut() throws {
        let command = try XCTUnwrap(Command.named(SiteDataReload.command))
        XCTAssertEqual(command.section, .view)
        XCTAssertNil(command.defaultKey)
        XCTAssertTrue(command.found(by: "Clear Site Data", key: nil))
        let shortcut = KeyCombo("r", shift: true, option: true, control: true)
        ShortcutStore(settings: testWindows.preferences.store).assign(shortcut, to: command.id)
        XCTAssertEqual(ShortcutStore(settings: testWindows.preferences.store).customCommand(on: shortcut)?.id, command.id)
        XCTAssertEqual(SiteDataReload.site(at: URL(string: "https://app.example.co.uk:8080/login")), "example.co.uk")
        XCTAssertTrue(SiteDataReload.includes(".accounts.example.co.uk", in: "example.co.uk"))
        XCTAssertFalse(SiteDataReload.includes("notexample.co.uk", in: "example.co.uk"))
        XCTAssertNotEqual(SiteDataReload.site(at: URL(string: "https://one.github.io")), "github.io")
        XCTAssertEqual(SiteDataReload.site(at: URL(string: "http://[::1]:8080")), "::1")
        XCTAssertTrue(SiteDataReload.includes("[::1]", in: "::1"))
        XCTAssertNil(SiteDataReload.site(at: URL(string: "file:///tmp/index.html")))
        XCTAssertNil(SiteDataReload.site(at: URL(string: "search://settings")))
    }

    func testAsksAgainAfterCancel() async {
        _ = NSApplication.shared
        let web = view(in: .nonPersistent())
        var prompts = 0
        for _ in 0..<2 {
            let shouldReload = await sessions.resets.run(site: "example.com", in: web.configuration.websiteDataStore,
                                                  over: web, stillThere: { true }) { alert, _ in
                prompts += 1
                XCTAssertEqual(alert.messageText, "Clear data for example.com and reload?")
                XCTAssertFalse(alert.showsSuppressionButton)
                return Future { $0(.success(.alertSecondButtonReturn)) }
            }
            XCTAssertFalse(shouldReload, "A cancelled reset reloaded the page")
        }
        XCTAssertEqual(prompts, 2)
    }

    func testLeavingThePageWhileTheSheetIsOpenKeepsItsData() async throws {
        _ = NSApplication.shared
        let store = WKWebsiteDataStore.nonPersistent()
        let page = view(in: store)
        let marker = try XCTUnwrap(HTTPCookie(properties: [
            .name: "marker", .value: "kept", .domain: "example.com", .path: "/",
        ]))
        await store.httpCookieStore.setCookie(marker)
        var current = true
        let reload = await sessions.resets.run(site: "example.com", in: store, over: page,
                                              stillThere: { current }) { _, _ in
            current = false
            return Future { $0(.success(.alertFirstButtonReturn)) }
        }
        XCTAssertFalse(reload)
        let left = await store.httpCookieStore.allCookies()
        XCTAssertEqual(left.map(\.value), ["kept"])
    }

    func testClearsBeforeReloadAndKeepsOtherSitesAndStores() async throws {
        _ = NSApplication.shared
        let server = try LocalPageServer(["/page": .init(type: "text/html", body: "<title>Page</title>")])
        let address = server.url("/page")
        var other = try XCTUnwrap(URLComponents(url: address, resolvingAgainstBaseURL: false))
        other.host = "localhost"
        let otherAddress = try XCTUnwrap(other.url)
        let store = WKWebsiteDataStore.nonPersistent()
        let target = view(in: store)
        let otherSite = view(in: store)
        let otherStore = view(in: .nonPersistent())
        try await open(target, at: address)
        try await open(otherSite, at: otherAddress)
        try await open(otherStore, at: address)
        for web in [target, otherSite, otherStore] {
            _ = try await web.evaluateJavaScript("""
                localStorage.setItem('kept', 'yes');
                sessionStorage.setItem('kept', 'yes');
                document.cookie = 'searchTest=kept; path=/';
                """)
            let hasData = try await data(in: web)
            XCTAssertEqual(hasData, "yes|yes|searchTest=kept")
        }
        let loaded = expectation(description: "reloaded after clearing")
        let delegate = Navigation { loaded.fulfill() }
        target.navigationDelegate = delegate
        let site = try XCTUnwrap(SiteDataReload.site(at: address))
        let shouldReload = await sessions.resets.run(site: site, in: store, over: target, stillThere: { true }) { _, _ in
            Future { $0(.success(.alertFirstButtonReturn)) }
        }
        XCTAssertTrue(shouldReload)
        if shouldReload { target.reloadFromOrigin() }
        await fulfillment(of: [loaded], timeout: 10)
        withExtendedLifetime(delegate) {}
        let reset = try await data(in: target)
        let keptSite = try await data(in: otherSite)
        let keptStore = try await data(in: otherStore)
        XCTAssertEqual(reset, "||")
        XCTAssertEqual(keptSite, "yes|yes|searchTest=kept")
        XCTAssertEqual(keptStore, "yes|yes|searchTest=kept")
    }

    func testClearsTheSitesSavedSessionCookiesOnly() async throws {
        let id = UUID()
        let file = testFolder.appendingPathComponent("session-cookies-\(id.uuidString.lowercased()).json")
        do {
            let store = WKWebsiteDataStore(forIdentifier: id)
            sessions.cookies.keep(store)
            let jar = store.httpCookieStore
            defer { sessions.cookies.forget(identifier: id) }
            func cookie(for host: String) throws -> HTTPCookie {
                try XCTUnwrap(HTTPCookie(properties: [.name: "marker", .value: "test", .domain: host, .path: "/"]))
            }
            let target = try cookie(for: ".accounts.example.com")
            let other = try cookie(for: ".other-example.com")
            await jar.setCookie(target)
            await jar.setCookie(other)
            XCTAssertTrue(SessionCookies.write(.keeping([target, other]), to: file))
            await sessions.resets.clear("example.com", in: store)
            let live = await jar.allCookies()
            let saved = try JSONDecoder().decode(SavedCookies.self, from: Data(contentsOf: file))
            XCTAssertEqual(live.map(\.domain), [other.domain])
            XCTAssertEqual(saved.cookies.map(\.domain), [other.domain])
        }
        // WebKit can keep the named store open for a turn after its last use.
        try? await WKWebsiteDataStore.remove(forIdentifier: id)
    }

    private func view(in store: WKWebsiteDataStore) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        return WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
    }

    private func open(_ web: WKWebView, at address: URL) async throws {
        let loaded = expectation(description: "loaded \(address)")
        let delegate = Navigation { loaded.fulfill() }
        web.navigationDelegate = delegate
        web.load(URLRequest(url: address))
        await fulfillment(of: [loaded], timeout: 10)
        withExtendedLifetime(delegate) {}
        XCTAssertEqual(web.url, address)
    }

    private func data(in web: WKWebView) async throws -> String? {
        try await web.evaluateJavaScript("[localStorage.getItem('kept'), sessionStorage.getItem('kept'), document.cookie].join('|')") as? String
    }

    private final class Navigation: NSObject, WKNavigationDelegate {
        let done: () -> Void
        init(_ done: @escaping () -> Void) { self.done = done }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
    }
}
