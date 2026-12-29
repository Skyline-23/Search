import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class TabEditObserverTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testReplacingTheFieldKeepsBothObserversUntilTheBrowserGoesAway() async throws {
        weak var offers: AnyCancellable?
        weak var card: AnyCancellable?
        weak var owner: Browser?
        try autoreleasepool {
            let browser = testWindows.makeWindow(record: WindowRecord())
            defer { browser.closeAll() }
            owner = browser
            let field = NSView()
            browser.popovers.tabOffers.follow(browser, anchor: field)
            SiteCardPanel.follow(browser, anchor: field)
            offers = try XCTUnwrap(browser.tabEditor.offersWatch)
            card = try XCTUnwrap(browser.tabEditor.siteCardWatch)

            let replacement = NSView()
            browser.popovers.tabOffers.follow(browser, anchor: replacement)
            SiteCardPanel.follow(browser, anchor: replacement)
            XCTAssertTrue(offers === browser.tabEditor.offersWatch)
            XCTAssertTrue(card === browser.tabEditor.siteCardWatch)
        }
        // Let any work already queued for the browser run.
        for _ in 0..<50 where owner != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(owner)
        XCTAssertNil(offers)
        XCTAssertNil(card)
    }

    func testAClosingEditCannotDismissAnotherWindowsOffers() async throws {
        _ = NSApplication.shared
        let first = testWindows.makeWindow(record: WindowRecord())
        let second = testWindows.makeWindow(record: WindowRecord())
        func mount(_ browser: Browser) -> NSWindow {
            let frame = NSRect(x: -20_000, y: -20_000, width: 480, height: 280)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let field = NSTextField(frame: NSRect(x: 10, y: 220, width: 320, height: 24))
            window.contentView?.addSubview(field)
            browser.window = window
            window.orderFrontRegardless()
            browser.popovers.tabOffers.follow(browser, anchor: field)
            return window
        }
        let left = mount(first)
        let right = mount(second)
        defer {
            for browser in [first, second] {
                browser.cancelTabEdit()
                browser.closeAll()
            }
            left.close()
            right.close()
        }
        func offer(_ browser: Browser) throws {
            let tab = try XCTUnwrap(browser.active)
            let url = try XCTUnwrap(URL(string: "https://example.invalid"))
            browser.editingTab = tab.id
            browser.tabOffers = [Suggestion(key: "Page", title: "Page", url: url, kind: .open, tab: tab.id)]
        }
        try offer(first)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(left.childWindows?.count ?? 0, 1)
        XCTAssertEqual(right.childWindows?.count ?? 0, 0)
        try offer(second)
        try await Task.sleep(for: .milliseconds(120))
        first.tabOffers = []
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(left.childWindows?.count ?? 0, 0)
        XCTAssertEqual(right.childWindows?.count ?? 0, 1)
        second.tabOffers = []
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(right.childWindows?.count ?? 0, 0)
    }
}
