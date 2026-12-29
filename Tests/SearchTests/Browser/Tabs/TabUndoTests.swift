import AppKit
import XCTest
@testable import Search

@MainActor
final class TabUndoTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func window(in app: Browsers) -> Browser {
        _ = NSApplication.shared
        let browser = app.makeWindow(record: WindowRecord())
        for number in 1...3 {
            browser.newTab().restore(url: URL(string: "https://tab.example/\(number)")!, title: "Tab \(number)")
        }
        addTeardownBlock { @MainActor in browser.closeAll() }
        return browser
    }

    func testACloseSupersedesAMoveInTheSameApplicationOnly() throws {
        let left = isolatedWindows(), right = isolatedWindows()
        let a = window(in: left), b = window(in: left), other = window(in: right)
        a.undoableMove { a.rearrangeTabs(Array(a.tabs.reversed())) }
        other.undoableMove { other.rearrangeTabs(Array(other.tabs.reversed())) }
        XCTAssertTrue(a.canUndoMove)
        XCTAssertTrue(other.canUndoMove)
        let tab = try XCTUnwrap(b.tabs.last)
        b.remember(tab, at: b.tabs.count - 1)
        XCTAssertTrue(b.canUndoClose)
        XCTAssertFalse(a.canUndoMove)
        XCTAssertFalse(a.canUndoClose)
        XCTAssertTrue(other.canUndoMove)
        left.undo.clear()
        XCTAssertFalse(b.canUndoClose)
        XCTAssertTrue(other.canUndoMove)
    }

    func testNestedMovesRestoreTheOriginalOrderAndANoopKeepsTheUndo() {
        let browser = window(in: isolatedWindows())
        let order = browser.tabs.map(\.id)
        browser.undoableMove {
            browser.rearrangeTabs(Array(browser.tabs.reversed()))
            browser.undoableMove {
                var row = browser.tabs
                row.swapAt(0, 1)
                browser.rearrangeTabs(row)
            }
        }
        browser.undoableMove {}
        XCTAssertTrue(browser.canUndoMove)
        browser.undoMove()
        XCTAssertEqual(browser.tabs.map(\.id), order)
        XCTAssertFalse(browser.canUndoMove)
    }
}
