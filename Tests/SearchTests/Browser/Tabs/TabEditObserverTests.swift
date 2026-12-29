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
            browser.popovers.siteCard.follow(browser, anchor: field)
            offers = try XCTUnwrap(browser.tabEditor.offersWatch)
            card = try XCTUnwrap(browser.tabEditor.siteCardWatch)

            let replacement = NSView()
            browser.popovers.tabOffers.follow(browser, anchor: replacement)
            browser.popovers.siteCard.follow(browser, anchor: replacement)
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

    func testClosingAWindowReleasesScheduledEditsBeforeTheNextRunLoop() throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        let tab = try XCTUnwrap(browser.active)
        let field = NSTextField()
        browser.popovers.tabOffers.follow(browser, anchor: field)
        browser.popovers.siteCard.follow(browser, anchor: field)
        browser.prefs.tabClickRenames = true
        browser.clickedTabOnScreen(tab, clicks: 1)
        browser.popovers.siteCard.show(for: tab, in: browser)
        XCTAssertNotNil(browser.tabEditor.pendingClick)
        XCTAssertNotNil(browser.tabEditor.openCard)
        browser.closeAll()
        XCTAssertNil(browser.tabEditor.pendingClick)
        XCTAssertNil(browser.tabEditor.openCard)
        XCTAssertNil(browser.tabEditor.offersWatch)
        XCTAssertNil(browser.tabEditor.siteCardWatch)
        XCTAssertNil(browser.tabEditor.field)
        // A last SwiftUI reconciliation may still try to attach the field.
        browser.popovers.tabOffers.follow(browser, anchor: field)
        browser.popovers.siteCard.follow(browser, anchor: field)
        XCTAssertNil(browser.tabEditor.offersWatch)
        XCTAssertNil(browser.tabEditor.siteCardWatch)
    }

    func testAnEditEndingElsewhereLeavesTheCurrentCardAlone() async throws {
        _ = NSApplication.shared
        let first = testWindows.makeWindow(record: WindowRecord())
        let second = testWindows.makeWindow(record: WindowRecord())
        defer {
            if !first.retired { first.closeAll() }
            if !second.retired { second.closeAll() }
        }
        let window = try showInformation(in: second)
        defer { window.close() }
        let cards = second.popovers.siteCard
        XCTAssertTrue(cards.shownTab(in: second) === second.active)
        first.popovers.siteCard.follow(first, anchor: NSTextField())
        first.cancelTabEdit()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(cards.shownTab(in: second) === second.active)
        XCTAssertEqual(window.childWindows?.count ?? 0, 1)
        first.closeAll()
        XCTAssertTrue(cards.shownTab(in: second) === second.active)
        second.closeAll()
        XCTAssertNil(cards.shownTab(in: second))
        XCTAssertEqual(window.childWindows?.count ?? 0, 0)
    }

    func testOnlyTheCardThatHeardTheOutsideClickCloses() throws {
        _ = NSApplication.shared
        let events = PassthroughSubject<WindowInput.Event, Never>()
        let registry = isolatedWindows(input: .events(events.eraseToAnyPublisher()))
        let first = registry.makeWindow(record: WindowRecord())
        let second = testWindows.makeWindow(record: WindowRecord())
        let left = try showInformation(in: first)
        let right = try showInformation(in: second)
        defer {
            first.closeAll()
            second.closeAll()
            left.close()
            right.close()
        }
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 12, y: 12), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: left.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        events.send(WindowInput.Event(click))
        XCTAssertNil(first.popovers.siteCard.shownTab(in: first))
        XCTAssertTrue(second.popovers.siteCard.shownTab(in: second) === second.active)
    }

    private func showInformation(in browser: Browser) throws -> NSWindow {
        let tab = try XCTUnwrap(browser.active)
        tab.restore(url: try XCTUnwrap(URL(string: "https://example.invalid")), title: "Page")
        let frame = NSRect(x: -20_000, y: -20_000, width: 480, height: 280)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 10, y: 220, width: 320, height: 24))
        window.contentView?.addSubview(field)
        browser.window = window
        window.orderFrontRegardless()
        browser.popovers.siteCard.toggle(for: tab, in: browser, under: field, button: field)
        return window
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
