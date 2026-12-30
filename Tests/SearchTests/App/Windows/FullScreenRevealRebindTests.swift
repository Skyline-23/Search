import AppKit
import XCTest
@testable import Search

/// One full-screen reveal to a window (FullScreenReveal.of), rebound to
/// whichever browser a trade puts in it.
@MainActor
final class FullScreenRevealRebindTests: WindowTestCase {
    override class func setUp() { TestWorld.enter(); super.setUp() }

    func testOneRevealPerWindowRebound() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let a = testWindows.makeWindow(record: WindowRecord()), b = testWindows.makeWindow(record: WindowRecord())
        defer { window.close(); a.closeAll(); b.closeAll() }
        let first = FullScreenReveal.of(window, browser: a)
        first.entering()
        a.revealInset = 24
        let second = FullScreenReveal.of(window, browser: b)
        second.entering()
        XCTAssertTrue(first === second, "one reveal per window")
        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1, "no second accessory")
        XCTAssertEqual(a.revealInset, 0, "the browser that left has no inset")
    }

    /// Two windows trading browsers: the one rebound last must not zero the
    /// browser the other window's reveal now follows.
    func testTradeKeepsTheInsetOfTheBrowserNowInTheOtherWindow() {
        func window() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            return window
        }
        let one = window(), two = window()
        let a = testWindows.makeWindow(record: WindowRecord()), b = testWindows.makeWindow(record: WindowRecord())
        defer { one.close(); two.close(); a.closeAll(); b.closeAll() }
        _ = FullScreenReveal.of(one, browser: a)
        _ = FullScreenReveal.of(two, browser: b)
        _ = FullScreenReveal.of(one, browser: b)
        b.revealInset = 24
        _ = FullScreenReveal.of(two, browser: a)
        XCTAssertEqual(b.revealInset, 24, "b is followed in the other window now")
    }

    func testAReplacedWindowCannotClearTheInsetOfItsSuccessor() {
        let first = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let second = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let old = FullScreenReveal.of(first, browser: browser)
        _ = FullScreenReveal.of(second, browser: browser)
        browser.revealInset = 24
        old.measure()
        XCTAssertEqual(browser.revealInset, 24)
        old.leaving()
        XCTAssertEqual(browser.revealInset, 24)
    }

    func testClosingIsReboundWhenTheWindowChangesOwner() {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let first = isolatedWindows(), next = isolatedWindows()
        let a = first.makeWindow(record: WindowRecord()), b = next.makeWindow(record: WindowRecord())
        defer { a.closeAll(); b.closeAll() }
        _ = FullScreenReveal.of(window, browser: a)
        _ = FullScreenReveal.of(window, browser: b)
        b.revealInset = 24
        first.desktop.appEvents.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertEqual(b.revealInset, 24)
        next.desktop.appEvents.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertEqual(b.revealInset, 0)
    }

    func testAWindowReleasesItsRevealWithoutAnotherWindowOpening() {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        weak var observed: NSWindow?
        weak var watcher: FullScreenReveal?
        autoreleasepool {
            let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
            observed = window
            watcher = FullScreenReveal.of(window, browser: browser)
            XCTAssertNotNil(watcher)
        }
        XCTAssertNil(observed)
        XCTAssertNil(watcher)
    }
}
