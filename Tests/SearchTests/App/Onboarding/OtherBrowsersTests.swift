import AppKit
import WebKit
import XCTest
@testable import Search

@MainActor
final class OtherBrowsersTests: StoredPageTestCase {
    private lazy var routes = TestApplicationRoutes()

    override func configure(_ app: inout AppDependencies) {
        app.tools.routes = routes
    }

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testFeedbackUsesTheCurrentApplicationMailChoice() throws {
        let first = isolatedWindows()
        let other = isolatedWindows()
        let url = try XCTUnwrap(URL(string: "mailto:one@example.com"))
        first.preferences.webmail = .gmail
        XCTAssertEqual(first.mail.compose(for: url)?.host, "mail.google.com")
        XCTAssertNil(other.mail.compose(for: url))
        first.preferences.webmail = .none
        XCTAssertNil(first.mail.compose(for: url))
        Links.writeFeedback(in: first)
        XCTAssertEqual(first.linkProbe.mail, ["feedback: system"])
        XCTAssertTrue(other.linkProbe.mail.isEmpty)
    }

    func testTypedLinkAndMailResolutionBelongToThisApplication() throws {
        _ = NSApplication.shared
        let mine = TestApplicationRoutes()
        let theirs = TestApplicationRoutes()
        let one = isolatedWindows { $0.tools.routes = mine }
        let other = isolatedWindows { $0.tools.routes = theirs }
        let browser = one.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let viewer = URL(fileURLWithPath: "/Applications/TestViewer.app")
        mine.preferred["vnc"] = viewer
        browser.typed = "vnc://example.com"
        browser.submit()
        XCTAssertEqual(one.linkProbe.handedOff, ["vnc: typed"])
        XCTAssertEqual(mine.lookups.map(\.absoluteString), ["vnc://example.com"])
        XCTAssertTrue(theirs.lookups.isEmpty)
        XCTAssertTrue(other.linkProbe.handedOff.isEmpty)

        let link = try XCTUnwrap(URL(string: "mailto:one@example.com"))
        mine.preferred["mailto"] = Bundle.main.bundleURL
        mine.choices["mailto"] = [Bundle.main.bundleURL, viewer]
        XCTAssertEqual(one.mail.otherMailApp(for: link), viewer)
        XCTAssertNil(other.mail.otherMailApp(for: link))
        XCTAssertEqual(mine.lookups.suffix(2), [link, link])
        mine.preferred["mailto"] = viewer
        let count = mine.lookups.count
        XCTAssertEqual(one.mail.otherMailApp(for: link), viewer)
        XCTAssertEqual(mine.lookups.count, count + 1)
        XCTAssertTrue(mine.opened.isEmpty)
        XCTAssertTrue(theirs.opened.isEmpty)
    }

    private func app(_ name: String, _ id: String) -> OtherBrowsers.App {
        .init(id: id, name: name, path: URL(fileURLWithPath: "/Applications/\(name).app"))
    }

    func testOffByDefaultAndFindable() {
        let key = "menu.otherBrowsers"
        let saved = testWindows.preferences.store.object(forKey: key)
        defer { testWindows.preferences.store.set(saved, forKey: key) }
        testWindows.preferences.store.removeObject(forKey: key)
        let prefs = reloadedPreferences()
        XCTAssertFalse(prefs.offersOtherBrowsers)
        XCTAssertNil(testWindows.preferences.store.object(forKey: key))
        prefs.offersOtherBrowsers = true
        XCTAssertTrue(reloadedPreferences().offersOtherBrowsers)
        for word in ["another browser", "Firefox", "Chrome"] {
            XCTAssertTrue(SettingsIndex.find(word).contains { $0.page == .keyboard && $0.keys.contains(key) })
        }
    }

    func testPrivateOrNonWebAddressesNeverLookUpApps() {
        let tab = Tab(services: testWindows.pageServices)
        let url = URL(string: "https://example.com/")
        defer { XCTAssertEqual(routes.menuLookups, 0) }
        XCTAssertNil(OtherBrowsers(url, from: tab, enabled: false))
        XCTAssertNil(OtherBrowsers(url, from: Tab(services: testWindows.pageServices, shy: true), enabled: true))
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        XCTAssertNil(OtherBrowsers(url, from: Tab(services: testWindows.pageServices, configuration: config), enabled: true))
        for address in ["about:blank", "search://settings", "file:///test.html", "javascript:void(0)",
                        "https:///noHost", "https://name:password@example.com", "http://name@example.com"] {
            XCTAssertNil(OtherBrowsers(URL(string: address), from: tab, enabled: true), address)
        }
    }

    func testWebKitMenuUsesOnlyTheLinkFromThisRightClick() throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        let before = browser.prefs.offersOtherBrowsers
        defer {
            browser.prefs.offersOtherBrowsers = before
            browser.closeAll()
        }
        let tab = browser.benchOpen(try XCTUnwrap(URL(string: "about:blank")))
        let link = try XCTUnwrap(URL(string: "https://example.com/target"))
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        func offered() -> Bool {
            let menu = NSMenu()
            let open = NSMenuItem()
            open.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenLinkInNewWindow")
            menu.addItem(open)
            tab.web.willOpenMenu(menu, with: event)
            return menu.item(withTitle: "Open Link in Another Browser")?.submenu != nil
        }
        routes.browsers = [app("Firefox", "org.mozilla.firefox")]
        browser.prefs.offersOtherBrowsers = false
        tab.web.menuLink = (link, Date())
        XCTAssertFalse(offered())
        browser.prefs.offersOtherBrowsers = true
        tab.web.menuLink = (link, Date(timeIntervalSinceNow: -3))
        XCTAssertFalse(offered())
        tab.web.menuLink = (link, Date())
        XCTAssertTrue(offered())
        XCTAssertEqual(routes.menuLookups, 1)
        XCTAssertFalse(offered())
    }

    func testTheDestinationReceivesOnlyTheSelectedURLAndApplication() throws {
        let source = BrowserMenuSource(apps: routes, probe: nil)
        let link = try XCTUnwrap(URL(string: "https://example.com/one?item=2"))
        let chosen = app("Viewer", "test.viewer")
        source.open(link, in: chosen)
        XCTAssertEqual(routes.opened.count, 1)
        XCTAssertEqual(routes.opened.first?.url, link)
        XCTAssertEqual(routes.opened.first?.application, chosen.path)
        XCTAssertTrue(routes.lookups.isEmpty)
    }

    func testOnlyOtherAppsOnceEachAndTheChosenOneGetsTheAddress() throws {
        _ = NSApplication.shared
        let tab = Tab(services: testWindows.pageServices)
        let url = try XCTUnwrap(URL(string: "http://example.com:8080/a%20b?x=1#c"))
        let ours = app("Search", "com.officecommun.search")
        let safari = app("Safari", "com.apple.Safari")
        let firefox = app("Firefox", "org.mozilla.firefox")
        routes.browsers = [ours]
        XCTAssertNil(OtherBrowsers(url, from: tab, enabled: true))
        routes.browsers = [safari, ours, firefox, app("Safari Copy", safari.id)]
        let options = try XCTUnwrap(OtherBrowsers(url, from: tab, enabled: true))
        XCTAssertEqual(options.url, url)
        let menu = try XCTUnwrap(options.linkItem.submenu)
        XCTAssertEqual(menu.items.map(\.title), ["Firefox", "Safari"])
        let other = isolatedWindows()
        menu.performActionForItem(at: 0)
        XCTAssertEqual(testWindows.linkProbe.handedOff, ["browser: org.mozilla.firefox"])
        XCTAssertTrue(other.linkProbe.handedOff.isEmpty)
    }
}
