import AppKit
import Combine
import XCTest
@testable import Search

/// Kept in the browser's row (Open in, or Open in another space), the small
/// window lets go of its page before the browser takes it, so its stage,
/// left behind in the closed window, can't take the page back (#2477).
@MainActor
final class LittleKeepTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
    }

    func testChoosingADestinationDismissesTheMenuBeforeSendingTheChoice() {
        let here = UUID()
        let menu = LittleSpaces(windows: testWindows, chosen: here)
        XCTAssertEqual(menu.home, here)
        var choices = [UUID?]()
        let subscription = menu.destinations.sink { choice in
            XCTAssertFalse(menu.open)
            XCTAssertNil(menu.marked)
            choices.append(choice)
        }
        let there = UUID()
        menu.toggle()
        menu.marked = there
        menu.choose(there)
        menu.choose()
        XCTAssertEqual(choices, [there, nil])
        subscription.cancel()
        menu.choose(there)
        XCTAssertEqual(choices.count, 2)
    }

    func testAClosedWindowCannotMoveItsPageAgainFromARetainedMenu() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        let tab = Tab(services: testWindows.pageServices)
        testWindows.littleWindows.show(tab, for: browser, front: false)
        let little = try XCTUnwrap(testWindows.littleWindows.holding(tab.id))
        little.close()
        let before = testWindows.all.map { $0.tabs.map(\.id) }
        little.spaces.choose()
        XCTAssertEqual(testWindows.all.map { $0.tabs.map(\.id) }, before)
    }

    func testKeptTheClosedWindowHoldsNothingThatCouldTakeThePageBack() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        let tab = Tab(services: testWindows.pageServices)
        testWindows.littleWindows.show(tab, for: browser, front: false)
        let little = try XCTUnwrap(testWindows.littleWindows.holding(tab.id))
        let window = try XCTUnwrap(NSApp.window(withWindowNumber: little.windowNumber))
        XCTAssertNotNil(window.contentView)

        little.keep(into: browser)

        XCTAssertNil(window.contentView, "the closed small window still holds its page stage")
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(browser.tabs.contains { $0 === tab })
        XCTAssertNil(testWindows.littleWindows.holding(tab.id))
    }
}
