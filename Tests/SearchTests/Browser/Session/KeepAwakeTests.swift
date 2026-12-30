import AppKit
import EventDelivery
import WebKit
import XCTest
@testable import Search

@MainActor
final class KeepAwakeTests: WindowTestCase {
    private var browser: Browser!

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        browser = testWindows.makeWindow(record: WindowRecord())
        browser.prefs.keepsSitesAwake = false
        browser.prefs.awakeSites = []
    }

    override func tearDown() async throws {
        browser.closeAll()
        browser.prefs.keepsSitesAwake = false
        browser.prefs.awakeSites = []
        browser.prefs.tabLife = .never
        browser = nil
        try await super.tearDown()
    }

    func testCloseDelayBelongsToTheWindowThatChoseIt() {
        let other = isolatedWindows().makeWindow(record: WindowRecord())
        defer { other.closeAll() }
        browser.prefs.tabLife = .halfDay
        other.prefs.tabLife = .halfDay
        browser.prefs.store.set(123.0, forKey: "close.after")
        other.prefs.store.set(456.0, forKey: "close.after")
        XCTAssertEqual(browser.closeAfter, 123)
        XCTAssertEqual(other.closeAfter, 456)
        browser.prefs.tabLife = .never
        XCTAssertNil(browser.closeAfter)
    }

    private func tab(_ url: String, privateMode: Bool = false) -> Tab {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let tab = Tab(services: testWindows.pageServices, shy: privateMode, configuration: configuration)
        tab.setAddressOptimistically(URL(string: url)!)
        return tab
    }

    func testSleepWatchersStopOnlyWhenTheWindowIsRetired() throws {
        let timer = try XCTUnwrap(browser.dozing)
        let pressure = try XCTUnwrap(browser.pressure)

        browser.shut = true
        browser.sleepShut()
        XCTAssertTrue(timer.isValid)
        XCTAssertFalse(pressure.isCancelled)

        browser.closeAll()
        XCTAssertFalse(timer.isValid)
        XCTAssertTrue(pressure.isCancelled)
    }

    func testOptInExactHostsAndPersistence() {
        let page = tab("https://EXAMPLE.com:8443/path")
        browser.keepAwake(true, for: page)
        XCTAssertFalse(browser.keepsAwake(page))
        browser.prefs.keepsSitesAwake = true
        XCTAssertTrue(browser.keepsAwake(page))
        XCTAssertTrue(browser.keepsAwake(tab("http://example.com/other")))
        XCTAssertFalse(browser.keepsAwake(tab("https://sub.example.com")))
        XCTAssertFalse(browser.keepsAwake(tab("https://example.company")))
        XCTAssertFalse(browser.keepsAwake(tab("file:///example.com")))
        XCTAssertEqual(reloadedPreferences().awakeSites, ["example.com"])
        browser.prefs.keepsSitesAwake = false
        XCTAssertFalse(browser.keepsAwake(page))
        XCTAssertEqual(browser.prefs.awakeSites, ["example.com"])
        browser.keepAwake(false, for: page)
        XCTAssertTrue(reloadedPreferences().awakeSites.isEmpty)
    }

    func testPrivateChoicesNeverReadOrWriteNormalChoices() {
        browser.prefs.keepsSitesAwake = true
        browser.keepAwake(true, for: tab("https://example.com"))
        let privatePage = tab("https://example.com", privateMode: true)
        XCTAssertFalse(browser.keepsAwake(privatePage))
        browser.keepAwake(true, for: privatePage)
        XCTAssertTrue(browser.keepsAwake(privatePage))
        XCTAssertFalse(browser.keepsAwake(tab("https://example.com", privateMode: true)))
        privatePage.setAddressOptimistically(URL(string: "https://other.example")!)
        XCTAssertFalse(browser.keepsAwake(privatePage))
        browser.keepAwake(true, for: privatePage)
        XCTAssertEqual(reloadedPreferences().awakeSites, ["example.com"])
        XCTAssertNil(privatePage.built, "Checking an exception must not load a page")
    }

    func testExceptionAddedDuringFormCheckPreventsDiscard() async {
        browser.prefs.keepsSitesAwake = true
        let page = tab("https://example.com")
        browser.insert(page, at: browser.tabs.count)
        _ = page.web
        let request = browser.sleep(page)
        browser.keepAwake(true, for: page)
        let reason = await request.presentedValue
        XCTAssertEqual(reason, "kept awake for this site")
        XCTAssertNotNil(page.built)
    }

    func testExceptionPreventsSleepAndAutomaticClosureButNotManualClose() async throws {
        browser.prefs.keepsSitesAwake = true
        browser.prefs.tabLife = .halfDay
        let page = tab("https://example.com")
        _ = page.web
        page.touch(at: .distantPast)
        browser.prepare(page)
        browser.insert(page, at: browser.tabs.count)
        browser.keepAwake(true, for: page)
        XCTAssertEqual(browser.awake(because: page), "kept awake for this site")
        XCTAssertEqual(browser.stays(because: page), "kept awake for this site")
        browser.sleepIdle(within: 0)
        browser.closeLeftAlone()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNotNil(page.built)
        XCTAssertTrue(browser.tabs.contains { $0 === page })
        browser.keepAwake(false, for: page)
        XCTAssertNil(browser.busy(page))
        browser.keepAwake(true, for: page)
        browser.close(page)
        XCTAssertFalse(browser.tabs.contains { $0 === page })
    }
}
