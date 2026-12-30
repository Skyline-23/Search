import AppKit
import WebKit
import XCTest
@testable import Search

/// Which tab a page's notification names and a click on it brings forward
/// (#776). Only the choice: what shows a tab and brings the app forward is never
/// run here, no window is made, and no page is loaded.
@MainActor
final class NotificationTabTests: StoredPageTestCase {
    private let site = "https://chat.example"
    private var browsers: [Browser] = []

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        // A new window starts with the row last saved, and a saved tab in
        // front would load: each test starts from none, and leaves none.
        testWindows.sessions.write(Space.firstID, Session.Shape(tabs: [], active: 0), true)
    }

    override func tearDown() async throws {
        for browser in browsers { browser.closeAll() }
        browsers = []
        existingTestWindows?.sessions.write(Space.firstID, Session.Shape(tabs: [], active: 0), true)
        XCTAssertTrue(NSApp.windows.allSatisfy { !$0.isVisible }, "a window was shown")
        XCTAssertFalse(NSApp.isActive, "the app came forward")
        try await super.tearDown()
    }

    /// A window that is never put on a screen.
    private func window() -> Browser {
        let browser = testWindows.makeWindow(record: WindowRecord())
        browsers.append(browser)
        return browser
    }

    private func go(_ tab: Search.Tab, to address: String) throws {
        tab.restore(url: try XCTUnwrap(URL(string: address)), title: "A page")
    }

    /// A new tab at an address, in the row. Given the address once it is the
    /// one in front, as selecting a tab that has one starts to load it.
    private func tab(in browser: Browser, at address: String) throws -> Search.Tab {
        browser.newTab()
        let tab = try XCTUnwrap(browser.active)
        try go(tab, to: address)
        return tab
    }

    /// What a click finds: the notification as it was posted.
    private func chosen(tab id: String? = nil, from store: WKWebsiteDataStore?) -> (Browser, Search.Tab)? {
        var info: [AnyHashable: Any] = ["search.kind": "page", "search.id": "1", "search.origin": site]
        if let id { info[SiteNotifications.senderKey] = id }
        return SiteNotifications.tabToBringForward(info, from: store, among: browsers)
    }

    /// What is posted, not just what a click does with it: built from the
    /// page's own web view, it leads back to that tab, either of the two.
    func testPageProvidersBindOnlyToTheirOwnProcessPool() throws {
        let other = isolatedWindows()
        let first = SiteNotifications(preferences: testWindows.preferences, windows: testWindows, deliver: false)
        let second = SiteNotifications(preferences: other.preferences, windows: other, deliver: false)
        let a = WKWebView(frame: .zero, configuration: testWindows.pageServices.configuration(shy: true))
        let b = WKWebView(frame: .zero, configuration: other.pageServices.configuration(shy: true))
        XCTAssertFalse(first.pages.provide(b))
        XCTAssertTrue(first.pages.provide(a))
        XCTAssertTrue(second.pages.provide(b))
        XCTAssertFalse(second.pages.provide(a))
        XCTAssertTrue(first.pages.provide(a))
        XCTAssertTrue(first.recorded.isEmpty && second.recorded.isEmpty)
    }

    func testTheNotificationReplyOwnsItsWorkerData() throws {
        let message = NSMutableDictionary(dictionary: ["body": Data([0, 1, 255]), "sent": Date(timeIntervalSince1970: 42)])
        let payload = try XCTUnwrap(SiteNotificationPayload(["search.data": message, "search.kind": "worker"]))
        message.removeAllObjects()
        let info = try XCTUnwrap(payload.info)
        let worker = try XCTUnwrap(info["search.data"] as? NSDictionary)
        XCTAssertEqual(worker["body"] as? Data, Data([0, 1, 255]))
        XCTAssertEqual(worker["sent"] as? Date, Date(timeIntervalSince1970: 42))
        XCTAssertEqual(info["search.kind"] as? String, "worker")
    }

    func testANotificationNamesTheTabOfThePageThatSentIt() throws {
        let browser = window()
        let first = try tab(in: browser, at: "https://chat.example/one")
        let second = try tab(in: browser, at: "https://chat.example/two")
        for sender in [first, second] {
            let info = PageNotifications.info(id: 1, origin: site, web: sender.web, among: browsers)
            XCTAssertEqual(info[SiteNotifications.senderKey] as? String, sender.id.uuidString)
            XCTAssertTrue(SiteNotifications.tabToBringForward(info, from: sender.store, among: browsers)?.1 === sender)
            // On a test run this keeps what it would have posted, for the bench.
            browser.webPermissions.notifications.post(id: "page|1", title: "A title", body: "", origin: site, tag: "", info: info)
            XCTAssertEqual(browser.webPermissions.notifications.recorded.last?["tab"], sender.id.uuidString)
        }
    }

    func testAPageInNoTabNamesNone() throws {
        let browser = window()
        let first = try tab(in: browser, at: "https://chat.example/one")
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let info = PageNotifications.info(id: 1, origin: site, web: WKWebView(frame: .zero, configuration: configuration), among: browsers)
        XCTAssertEqual(info[SiteNotifications.senderKey] as? String, "")
        XCTAssertTrue(SiteNotifications.tabToBringForward(info, from: first.store, among: browsers)?.1 === first)
    }

    func testTheTabThatSentItIsChosenAndNotTheFirst() throws {
        let browser = window()
        let first = try tab(in: browser, at: "https://chat.example/one")
        let second = try tab(in: browser, at: "https://chat.example/two")
        let third = try tab(in: browser, at: "https://chat.example/three")
        XCTAssertTrue(chosen(tab: second.id.uuidString, from: second.store)?.1 === second)
        XCTAssertTrue(chosen(tab: third.id.uuidString, from: third.store)?.1 === third)
        XCTAssertTrue(chosen(tab: first.id.uuidString, from: first.store)?.1 === first)
    }

    func testASenderOnAnotherSiteNowFallsBackToTheFirstStillThere() throws {
        let browser = window()
        let first = try tab(in: browser, at: "https://chat.example/one")
        let sender = try tab(in: browser, at: "https://chat.example/two")
        try go(sender, to: "https://elsewhere.example/")
        XCTAssertTrue(chosen(tab: sender.id.uuidString, from: sender.store)?.1 === first)
    }

    func testASenderThatWasClosedFallsBackToTheFirstStillThere() throws {
        let browser = window()
        let first = try tab(in: browser, at: "https://chat.example/one")
        let sender = try tab(in: browser, at: "https://chat.example/two")
        browser.receive(Search.Tab(services: testWindows.pageServices)) // In front, so closing the sender selects nothing that would load.
        let id = sender.id.uuidString, store = sender.store
        browser.close(sender)
        XCTAssertFalse(browser.tabs.contains { $0 === sender })
        XCTAssertTrue(chosen(tab: id, from: store)?.1 === first)
    }

    /// A service worker's notification names no tab, and a page in no tab of
    /// a window, a peek, names none either: the first tab on the site.
    func testNoTabInTheNotificationLeavesTheChoiceAsItWas() throws {
        let browser = window()
        let first = try tab(in: browser, at: "https://chat.example/one")
        let second = try tab(in: browser, at: "https://chat.example/two")
        XCTAssertTrue(chosen(from: second.store)?.1 === first)
        XCTAssertTrue(chosen(from: nil)?.1 === first, "no store known either")
        XCTAssertTrue(chosen(tab: "", from: second.store)?.1 === first)
    }

    /// Tab ids are made at launch: one from before a restart matches nothing.
    func testAnIDFromBeforeARestartFallsBack() throws {
        let browser = window()
        let first = try tab(in: browser, at: "https://chat.example/one")
        _ = try tab(in: browser, at: "https://chat.example/two")
        XCTAssertTrue(chosen(tab: UUID().uuidString, from: nil)?.1 === first)
    }

    func testASenderMovedToAnotherWindowIsStillFound() throws {
        let from = window(), to = window()
        let first = try tab(in: from, at: "https://chat.example/one")
        // Taken across blank and not in front: nothing selected along the
        // way has an address to load. It gets its address on arriving.
        let sender = Search.Tab(services: testWindows.pageServices)
        from.receive(sender)
        from.receive(Search.Tab(services: testWindows.pageServices))
        from.moveToWindow(sender, to)
        XCTAssertTrue(to.tabs.contains { $0 === sender })
        XCTAssertFalse(from.tabs.contains { $0 === sender })
        try go(sender, to: "https://chat.example/two")
        XCTAssertTrue(first.store === sender.store, "so only being the sender can tell them apart")
        let found = chosen(tab: sender.id.uuidString, from: sender.store)
        XCTAssertTrue(found?.0 === to, "the window it is in now, to select it there")
        XCTAssertTrue(found?.1 === sender)
    }

    /// Moved to a window of another space since it sent, the sender uses that
    /// space's store, and the first tab still has the one it sent with.
    func testASenderOnAnotherStoreOfItsProfileIsStillFound() throws {
        let browser = window()
        let first = try tab(in: browser, at: "https://chat.example/one")
        // A bench tab keeps its own store. The fixture removes both.
        let config = testWindows.pageServices.configuration(store: stores.create())
        let sender = Search.Tab(services: testWindows.pageServices, bench: true, configuration: config)
        browser.receive(sender)
        try go(sender, to: "https://chat.example/two")
        XCTAssertFalse(first.store === sender.store)
        XCTAssertTrue(chosen(tab: sender.id.uuidString, from: first.store)?.1 === sender)
    }

    func testAPrivateTabIsNeverChosenEvenAsTheSender() throws {
        let browser = window()
        let first = try tab(in: browser, at: "https://chat.example/one")
        let hidden = Search.Tab(services: testWindows.pageServices, shy: true)
        browser.receive(hidden)
        try go(hidden, to: "https://chat.example/two")
        XCTAssertTrue(chosen(tab: hidden.id.uuidString, from: first.store)?.1 === first)
    }

    /// A store this window's profile doesn't hold stands for another
    /// profile's: nothing here is signed in as that person, the sender
    /// included, and nothing is brought forward.
    func testASenderOfAnotherProfileIsNeverChosen() throws {
        let browser = window()
        let sender = try tab(in: browser, at: "https://chat.example/one")
        XCTAssertNil(chosen(tab: sender.id.uuidString, from: .nonPersistent()))
    }

    func testNothingOnTheSiteChoosesNothing() throws {
        let browser = window()
        let sender = try tab(in: browser, at: "https://elsewhere.example/")
        XCTAssertNil(chosen(tab: sender.id.uuidString, from: sender.store))
    }
}
