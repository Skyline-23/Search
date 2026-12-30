import AppKit
import Combine
import WebKit
import SwiftUI
import XCTest
@testable import Search

/// Idea 1317: ⌘S on a glass window. The column keeps the glass it sat on
/// while it leaves, its own pane over the page that already has its room,
/// and takes the folded column's opaque ground only once it has gone: it
/// snapped to a flat colour mid-slide, and the white page showed through it
/// while the page was waited for.
@MainActor
final class FoldGlassTests: WindowTestCase {
    private var browser: Browser?
    private var restore: (() -> Void)?

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func tearDown() async throws {
        browser?.closeAll()
        restore?()
        try await super.tearDown()
    }

    func testWaitingForAResizeEndsWithoutChangingAnotherPage() async throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        self.browser = browser
        let page = PageView(surface: testWindows.pageServices.surface, frame: NSRect(x: 0, y: 0, width: 640, height: 480),
                            configuration: WKWebViewConfiguration())
        let other = PageView(surface: testWindows.pageServices.surface, frame: page.frame, configuration: WKWebViewConfiguration())
        browser.cover([page])
        XCTAssertNotNil(page.pendingFoldCover)
        XCTAssertNil(other.pendingFoldCover)
        browser.cover([other])
        XCTAssertNil(page.pendingFoldCover)
        XCTAssertNotNil(other.pendingFoldCover)
        other.setFrameSize(NSSize(width: 480, height: 480))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(other.pendingFoldCover)
        XCTAssertFalse(other.subviews.contains { $0 is FoldCover })
        XCTAssertTrue(page.subviews.allSatisfy { !($0 is FoldCover) })
    }

    func testRedrawDeadlineEndsOnceAndDoesNotDeliverAfterCancellation() async throws {
        _ = NSApplication.shared
        let page = PageView(surface: testWindows.pageServices.surface, frame: NSRect(x: 0, y: 0, width: 640, height: 480),
                            configuration: WKWebViewConfiguration())
        var delivered = 0
        let first = Browser.drawn([page], within: 0.01).sink { delivered += 1 }
        first.cancel()
        let second = Browser.drawn([page], within: 0.02).sink { delivered += 1 }
        defer { second.cancel() }
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(delivered, 1)
        page.setFrameSize(NSSize(width: 800, height: 600))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(delivered, 1)
    }

    func testTheColumnKeepsTheGlassUntilItHasGone() async throws {
        _ = NSApplication.shared
        let prefs = testWindows.preferences
        let previous = (prefs.glass, prefs.tabsLayout, prefs.sideHides)
        restore = { (prefs.glass, prefs.tabsLayout, prefs.sideHides) = previous }
        prefs.tabsLayout = .left
        prefs.sideHides = false
        prefs.glass = true
        let browser = testWindows.makeWindow(record: WindowRecord())
        self.browser = browser
        browser.folded = false
        XCTAssertTrue(browser.glassUnder)
        XCTAssertFalse(browser.columnGround, "at rest on glass: no ground of its own")

        browser.toggleFold()
        XCTAssertTrue(browser.folded)
        XCTAssertTrue(browser.columnGlass, "leaving: the glass comes along")
        XCTAssertFalse(browser.columnGround, "leaving: no opaque ground mid-slide")

        try await Task.sleep(for: .seconds(testWindows.preferences.motion.columnAway + 0.4))
        XCTAssertFalse(browser.columnGlass)
        XCTAssertTrue(browser.columnGround, "gone: the folded column's own ground, for when it comes out over the page")

        // Out over the page: opaque, as before.
        browser.toggleFold()
        XCTAssertFalse(browser.folded)
        XCTAssertFalse(browser.columnGlass)
        XCTAssertFalse(browser.columnGround)

        // Pressed twice at once: the second calls it off, the column stays.
        browser.toggleFold()
        browser.peek(true)
        XCTAssertFalse(browser.columnGlass, "a peek is the opaque folded column, as before")

        // Without glass, nothing changes.
        prefs.glass = false
        browser.peeking = false
        browser.folded = false
        browser.toggleFold()
        XCTAssertFalse(browser.columnGlass)
        XCTAssertTrue(browser.columnGround)
    }
}
