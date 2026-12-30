import AppKit
import WebKit
import XCTest
@testable import Search

/// One subscription per window. Preparing a tab again must not duplicate
/// events, and closing or moving it must release the old route.
@MainActor
final class TabListeningTests: WindowTestCase {
    private var browser: Browser!

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = testWindows.makeWindow(record: WindowRecord())
        browser.closeAll()
    }

    override func tearDown() async throws {
        browser?.closeAll()
        browser = nil
        try await super.tearDown()
    }

    private func tab(_ name: String) -> Tab {
        let tab = Tab(services: testWindows.pageServices, configuration: testWindows.pageServices.configuration(space: browser.spaceID))
        tab.restore(url: URL(string: "about:blank#\(name)")!, title: name)
        return tab
    }

    func testClosedTabsLeaveNothingInTheWindow() {
        let before = browser.listeningCount
        for i in 0..<40 {
            let page = tab("page\(i)")
            browser.insert(page, at: browser.tabs.count)
            browser.prepare(page)
            browser.close(page)
            XCTAssertNil(page.events)
        }
        XCTAssertEqual(browser.listeningCount, before)
    }

    func testATabIsListenedToOnceHoweverOftenItIsPrepared() {
        let page = tab("again")
        browser.insert(page, at: browser.tabs.count)
        browser.prepare(page)
        let once = page.events
        XCTAssertTrue(once === browser.tabEvents)
        browser.prepare(page)
        browser.prepare(page)
        XCTAssertTrue(page.events === once)
        browser.activeID = page.id
        var updates = 0
        let subscription = browser.objectWillChange.sink { updates += 1 }
        page.report(.blankChanged)
        XCTAssertEqual(updates, 1)
        subscription.cancel()
        page.noisy = true
        XCTAssertEqual(browser.sounding, [page.id])
        page.noisy = false
        XCTAssertTrue(browser.sounding.isEmpty)
    }

    func testOnlyTheNewWindowHearsChangesAfterRebinding() {
        let page = tab("moved")
        let next = testWindows.makeWindow(record: WindowRecord())
        defer { page.close(); next.closeAll() }
        browser.prepare(page)
        next.prepare(page)
        page.noisy = true
        XCTAssertTrue(browser.sounding.isEmpty)
        XCTAssertEqual(next.sounding, [page.id])
        page.stilled = true
        page.noisy = false
        XCTAssertEqual(next.sounding, [page.id])
        page.stilled = false
        XCTAssertTrue(next.sounding.isEmpty)
        page.close()
        page.noisy = true
        XCTAssertTrue(next.sounding.isEmpty)
    }

    func testPublishingAChangeNeverRetainsItsTab() {
        weak var released: Tab?
        autoreleasepool {
            let page = Tab(services: testWindows.pageServices, space: Space.firstID)
            released = page
            browser.prepare(page)
            page.muted = true
            page.close()
        }
        XCTAssertNil(released)
    }
}
