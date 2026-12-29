import AppKit
import XCTest
@testable import Search

@MainActor
final class TabRowIndexTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testAnotherWindowDoesNotInvalidateAnUnrelatedRow() {
        let a = Tab(), b = Tab()
        let first = TabRowIndex([a], groups: [])
        let second = TabRowIndex([b], groups: [])
        b.pin = "B"
        XCTAssertTrue(first.membership.valid)
        XCTAssertFalse(second.membership.valid)
        let moved = TabRowIndex([b, a], groups: [])
        XCTAssertFalse(first.membership.valid)
        XCTAssertTrue(moved.membership.valid)
        a.groupID = UUID()
        XCTAssertFalse(moved.membership.valid)
    }

    func testAnIndexNeverKeepsAClosedTabAliveThroughAMembership() {
        let survivor = Tab()
        weak var closed: Tab?
        do {
            let transient = Tab()
            closed = transient
            let index = TabRowIndex([transient, survivor], groups: [])
            XCTAssertEqual(index.groups[nil]?.count, 2)
        }
        XCTAssertNil(closed)
    }

    func testPinnedSplitOrderAndMembershipMatchAFullScan() throws {
        _ = NSApplication.shared
        let name = "row-\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        var app = AppDependencies.live
        app.preferences = Preferences(store: store, environment: .isolated)
        app.launch = .init { _ in }
        let browser = Browsers(pins: .isolated) { app }.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let prefs = browser.prefs
        prefs.usesTabGroups = false
        prefs.sidebar = true
        prefs.listsPins = true
        prefs.splitView = true
        let row = (0..<24).map { _ in Tab() }
        let group = TabGroup(id: UUID(), name: "A", collapsed: false)
        browser.tabGroups = [group]
        row[0].pin = "A"
        row[1].pin = "B"
        row[2].groupID = group.id
        browser.tabs = row
        browser.splits = [TabSplit(left: row[0].id, right: row[1].id)]
        XCTAssertEqual(browser.squarePins.map(\.id), [row[0].id])
        XCTAssertEqual(browser.tabs(in: group.id).map(\.id), [row[2].id])
        row[0].listed = true
        row[1].listed = true
        XCTAssertEqual(browser.listedPins.map(\.id), [row[0].id, row[1].id])

        var seed: UInt64 = 2917
        func choose(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 24) % UInt64(n))
        }
        for _ in 0..<500 {
            let tab = row[choose(row.count)]
            switch choose(9) {
            case 0: tab.pin = tab.pin == nil ? "P" : nil
            case 1: tab.listed.toggle()
            case 2: tab.groupID = tab.groupID == nil ? group.id : nil
            case 3: prefs.sidebar.toggle()
            case 4: prefs.listsPins.toggle()
            case 5: prefs.splitView.toggle()
            case 6: browser.pinless.toggle()
            case 7: browser.tabs.swapAt(choose(row.count), choose(row.count))
            default: browser.splits = browser.splits.isEmpty ? [TabSplit(left: row[0].id, right: row[1].id)] : []
            }

            let visible = browser.hidesPins ? [] : browser.tabs.filter { $0.pin != nil }
            let listed = visible.filter { prefs.showsPinRows && $0.listed }
            let squares = visible.filter { !(prefs.showsPinRows && $0.listed) && browser.standsInRow($0) }
            XCTAssertEqual(browser.squarePins.map(\.id), squares.map(\.id))
            XCTAssertEqual(browser.listedPins.map(\.id), listed.map(\.id))
            XCTAssertEqual(browser.pinnedCount, row.filter { $0.pin != nil }.count)
            for id in [group.id, nil] {
                let expected = browser.tabs.filter { $0.pin == nil && $0.groupID == id }
                XCTAssertEqual(browser.tabs(in: id).map(\.id), expected.map(\.id))
            }
        }
    }
}
