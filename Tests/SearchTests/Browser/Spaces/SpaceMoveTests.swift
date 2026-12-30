import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class SpaceMoveTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func window() -> (Browser, UUID) {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        browser.prefs.usesSpaces = true
        browser.prefs.newTabEveryTime = true
        let target = UUID()
        browser.spaces = [
            Space(id: browser.spaceID, name: "First", colour: 0),
            Space(id: target, name: "Second", colour: 1, sharesSignIns: false)
        ]
        return (browser, target)
    }

    private func drain() async {
        let turn = expectation(description: "Return from the draft review")
        DispatchQueue.main.async { turn.fulfill() }
        await fulfillment(of: [turn], timeout: 3)
    }

    func testDestinationRemovedDuringDraftReviewDoesNotChangeSelectionOrReportSuccess() async {
        let (browser, target) = window()
        defer { browser.closeAll() }
        let other = browser.newTab()
        let page = browser.newTab()
        browser.select(page)
        XCTAssertFalse(other === page)
        let original = browser.announcement
        browser.move([page], toSpace: target)
        XCTAssertEqual(browser.pageReads.count, 1)
        browser.spaces.removeAll { $0.id == target }
        await drain()
        XCTAssertEqual(browser.pageReads.count, 0)
        XCTAssertEqual(browser.announcement, original)
        XCTAssertEqual(browser.activeID, page.id)
        XCTAssertTrue(browser.tabs.contains { $0 === page })
        XCTAssertNil(browser.parked[target])
    }

    func testPageReplacedDuringDraftReviewStaysInItsSpace() async {
        let (browser, target) = window()
        defer { browser.closeAll() }
        let page = browser.newTab()
        browser.move([page], toSpace: target)
        XCTAssertEqual(browser.pageReads.count, 1)
        page.didCommit()
        await drain()
        XCTAssertEqual(browser.pageReads.count, 0)
        XCTAssertTrue(browser.tabs.contains { $0 === page })
        XCTAssertNil(browser.parked[target])
    }

    func testImmediateMovesReportTheirResultEvenToALateSubscriber() {
        let (browser, target) = window()
        defer { browser.closeAll() }
        let source = browser.spaceID
        let page = browser.newTab()
        var results: [Bool] = []
        let away = browser.move(page, toSpace: target, arrival: .stay)
        XCTAssertFalse(browser.tabs.contains { $0 === page })
        _ = away.sink { results.append($0) }
        _ = browser.move(page, toSpace: target).sink { results.append($0) }
        _ = browser.move(page, from: target, toSpace: source).sink { results.append($0) }
        XCTAssertEqual(results, [true, false, true])
        XCTAssertEqual(browser.tabs.filter { $0 === page }.count, 1)
        XCTAssertEqual(browser.pageReads.count, 0)
    }

    func testClosingDuringReviewDropsTheSelection() async {
        let (browser, target) = window()
        let page = browser.newTab()
        browser.move([page], toSpace: target)
        XCTAssertEqual(browser.pageReads.count, 1)
        browser.closeAll()
        await drain()
        XCTAssertEqual(browser.pageReads.count, 0)
        XCTAssertNil(browser.parked[target])
    }
}
