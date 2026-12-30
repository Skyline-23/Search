import AppKit
import XCTest
@testable import Search

@MainActor
final class ClosedRowKeyTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testSwitchingSpacesReusesTheSelectedRowsWithoutMovingTabs() throws {
        _ = NSApplication.shared
        let windows = isolatedWindows()
        let browser = windows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        browser.prefs.usesSpaces = true
        let first = browser.spaceID, second = UUID()
        browser.spaces = [Space(id: first, name: "First", colour: 0),
                          Space(id: second, name: "Second", colour: 1)]
        let leaving = (0..<9).map { _ in Tab(services: windows.pageServices, drawing: ()) }
        let arriving = (0..<12).map { _ in Tab(services: windows.pageServices, drawing: ()) }
        browser.showRow(leaving, active: leaving[2].id, blank: true)
        browser.parked[second] = Parked(tabs: arriving, active: arriving[9].id)
        let keys = leaving.map(browser.rowKey)
        browser.enter(second)
        XCTAssertEqual(browser.activeID, arriving[9].id)
        XCTAssertEqual(browser.looseRow.map(\.id), arriving.map(\.id))
        XCTAssertEqual(arriving[8...10].map(browser.rowKey), Array(keys[1...3]))
        XCTAssertEqual(Set(browser.spaceMotion.rowKeys.keys), Set(arriving.map(\.id)))
        XCTAssertEqual(Set(arriving.map(browser.rowKey)).count, arriving.count)
        browser.enter(first)
        XCTAssertEqual(browser.looseRow.map(\.id), leaving.map(\.id))
        XCTAssertEqual(browser.activeID, leaving[2].id)
        XCTAssertEqual(browser.looseRow.map(browser.rowKey), keys)
        XCTAssertEqual(Set(browser.spaceMotion.rowKeys.keys), Set(leaving.map(\.id)))
    }

    func testClosingLooseTabsDropsTheirKeysButKeepsTheOtherRows() throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let first = try XCTUnwrap(browser.active)
        let key = browser.rowKey(first)
        let url = try XCTUnwrap(URL(string: "about:blank#row"))
        for _ in 0..<8 {
            let tab = browser.open(url, foreground: true)
            XCTAssertNotEqual(browser.rowKey(tab), key)
            browser.close(tab)
            XCTAssertNil(browser.spaceMotion.rowKeys[tab.id])
        }
        XCTAssertEqual(browser.rowKey(first), key)
    }
}
