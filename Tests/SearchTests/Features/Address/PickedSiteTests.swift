import AppKit
import XCTest
@testable import Search

/// A site picked in the address field with Tab searches that field's own
/// words. The other places that take words, a tab's own editor, Paste and Go
/// and the launcher, have no site in sight, and searched on it too (#2771).
@MainActor
final class PickedSiteTests: WindowTestCase {
    private let page = URL(string: "http://127.0.0.1:9/page")!
    private let site = SearchSite(name: "Site", host: "site.example", template: "http://127.0.0.1:9/site?q=%s")
    private var previousPolicy: NSApplication.ActivationPolicy?
    private var browser: Browser!
    private var tab: Search.Tab!

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        previousPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.prohibited)
        set(\.searchesSites, true)
        set(\.engineSuggests, false)
        set(\.returnTakesTop, false)
        // Nothing typed here leaves the Mac.
        set(\.engine, .custom)
        set(\.customEngine, "http://127.0.0.1:9/main?q=%s")
        set(\.customSuggest, "http://127.0.0.1:9/suggest?q=%s")
        set(\.keywords, [Keyword(keyword: "zq", template: "http://127.0.0.1:9/shortcut?q=%s")])
        browser = testWindows.makeWindow(record: WindowRecord())
        browser.welcoming = false
        browser.newsShowing = false
        tab = try XCTUnwrap(browser.tabs.first)
        tab.restore(url: page, title: "Page")
        browser.select(tab)
        // ⌘L, then a site picked with Tab.
        browser.edit()
        browser.siteChip = site
    }

    override func tearDown() async throws {
        browser?.closeAll()
        browser = nil
        tab = nil
        if let previousPolicy { NSApp.setActivationPolicy(previousPolicy) }
        try await super.tearDown()
    }

    /// What each field should make of what it is given, the site aside.
    private let usual = [
        ("otters", "http://127.0.0.1:9/main?q=otters"),
        ("zq otters", "http://127.0.0.1:9/shortcut?q=otters"),
        ("http://127.0.0.1:9/typed", "http://127.0.0.1:9/typed"),
    ]

    func testTheAddressFieldSearchesTheSite() {
        browser.typed = "otters"
        browser.submit()
        XCTAssertEqual(tab.address?.absoluteString, "http://127.0.0.1:9/site?q=otters")
    }

    func testATabsOwnEditorPassesOverTheSite() {
        // Return, and a click somewhere else.
        for end in [{ $0.commitTabEdit() }, { $0.finishTabEdit() }] as [(Browser) -> Void] {
            for (words, place) in usual {
                browser.siteChip = site
                browser.beginTabEdit(tab, card: false)
                browser.tabDraft = words
                end(browser)
                XCTAssertEqual(tab.address?.absoluteString, place)
            }
        }
    }

    func testPasteAndGoPassesOverTheSite() {
        XCTAssertNotEqual(browser.pageServices.clipboard.board.name, NSPasteboard.Name.general)
        for (words, place) in usual {
            browser.edit()
            browser.siteChip = site
            browser.pageServices.clipboard.copy(words)
            browser.pasteAndGo()
            XCTAssertEqual(tab.address?.absoluteString, place)
        }
    }

    func testPasteAndGoInASmallWindowPassesOverTheSite() throws {
        XCTAssertNotEqual(browser.pageServices.clipboard.board.name, NSPasteboard.Name.general)
        let aside = Search.Tab(services: testWindows.pageServices)
        aside.restore(url: page, title: "Aside")
        testWindows.littleWindows.show(aside, for: browser, front: false)
        let little = try XCTUnwrap(testWindows.littleWindows.holding(aside.id))
        defer { little.close() }
        for (words, place) in usual {
            browser.pageServices.clipboard.copy(words)
            little.run("tabs.pasteAndGo")
            XCTAssertEqual(aside.address?.absoluteString, place)
        }
        XCTAssertEqual(browser.siteChip, site, "the field in the window keeps it")
    }

    func testTheLauncherPassesOverTheSite() {
        set(\.launcher, true)
        set(\.launcherLittle, false)
        set(\.bench, true)
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        browser.window = window
        let previous = testWindows.focus.browser
        testWindows.focus.set(browser)
        let launcher = testWindows.launcher
        defer {
            launcher.dismiss(keeping: false)
            testWindows.focus.set(previous)
            window.close()
        }
        for (words, place) in usual {
            browser.edit()
            browser.siteChip = site
            launcher.show()
            launcher.type(words)
            launcher.submit()
            XCTAssertEqual(browser.active?.address?.absoluteString, place)
        }
    }

    // MARK: - set up

    /// A preference for this test alone.
    private func set<Value>(_ path: ReferenceWritableKeyPath<Preferences, Value>, _ value: Value) {
        testWindows.preferences[keyPath: path] = value
    }
}
