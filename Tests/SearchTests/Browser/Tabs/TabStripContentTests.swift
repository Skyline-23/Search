import AppKit
import XCTest
@testable import Search

@MainActor
final class TabStripContentTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testVisibleSlotsMatchTheTabsDrawnAcrossGroupAndSplitChanges() {
        _ = NSApplication.shared
        let registry = isolatedWindows()
        let browser = registry.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let row = (0..<24).map { _ in Tab(services: browser.pageServices) }
        let groups = (0..<4).map { TabGroup(id: UUID(), name: "Group \($0)", collapsed: $0.isMultiple(of: 2)) }
        // An empty group, an unknown group and a folded active split all
        // have different effects on the available space.
        for tab in row.prefix(3) { tab.pin = "P" }
        for index in 3..<18 { row[index].groupID = groups[(index - 3) / 5].id }
        row.last?.groupID = UUID()
        browser.tabs = row
        browser.tabGroups = groups
        browser.splits = [TabSplit(left: row[0].id, right: row[1].id),
                          TabSplit(left: row[3].id, right: row[4].id),
                          TabSplit(left: row[18].id, right: row[19].id)]
        browser.prefs.sidebar = false
        for pinsHidden in [false, true] {
            browser.pinless = pinsHidden
            for split in [true, false] {
                browser.prefs.splitView = split
                for grouped in [true, false] {
                    browser.prefs.usesTabGroups = grouped
                    for active in [3, 4, 8, 17, 23] {
                        browser.activeID = row[active].id
                        check(browser, gap: 2)
                        check(browser, gap: 2.75)
                    }
                }
            }
        }
    }

    /// Independent reference assembled by scanning the input tabs.
    /// The layout uses the row index, including when pin visibility changes.
    private func check(_ browser: Browser, gap: CGFloat) {
        let items = TabStripContent(browser: browser, gap: gap)
        let shown = browser.drawnTabs
        let pins = shown.filter { $0.pin != nil }
        let grouped = browser.prefs.usesTabGroups
        let groups = grouped ? browser.tabGroups : []
        let tail = shown.filter { $0.pin == nil && (!grouped || browser.group(of: $0) == nil) }
        let paired = browser.pairedOff
        let members = groups.map { group in
            browser.tabs.filter {
                browser.group(of: $0) == group.id && !paired.contains($0.id)
                    && (!group.collapsed || $0.id == (browser.activeSplit?.left ?? browser.activeID))
            }
        }
        let spaced = GroupBand.spaced(groups, looseAfter: !tail.isEmpty)
        XCTAssertEqual(items.divider, TabBar.showsPinLine(shown, groups: groups.count))
        XCTAssertEqual(items.run.map(\.id), (grouped ? tail : shown).map(\.id))
        XCTAssertEqual(items.pins.map(\.id), (grouped ? pins : []).map(\.id))
        XCTAssertEqual(items.sections?.map(\.id) ?? [], groups.map(\.id))
        XCTAssertEqual(items.sections?.map { $0.members.map(\.id) } ?? [], members.map { $0.map(\.id) })
        XCTAssertEqual(Set(items.sections?.filter(\.spaced).map(\.id) ?? []), spaced)

        let loose = tail + members.flatMap { $0 }
        let occupied = pins.count + groups.count + loose.count
        let headings = groups.reduce(CGFloat.zero) { sum, group in
            sum + browser.tabText.heading(group.name, numbered: browser.prefs.showsTabShortcuts && group.collapsed)
        }
        var fixed = CGFloat(pins.count) * Metrics.pinWidth + headings
        fixed += CGFloat(max(0, occupied - 1)) * gap
        fixed += CGFloat(spaced.count) * (GroupBand.Air.space + gap - Metrics.tabGap)
        fixed += items.divider ? PinLine.width + gap : 0
        func extent(_ width: CGFloat) -> CGFloat {
            loose.reduce(fixed) { sum, tab in
                sum + (browser.split(for: tab) == nil ? width : min(210, max(136, width * 1.55)))
            }
        }
        for room: CGFloat in [0, 350, 2444, 6200] {
            let width = items.fit(in: room)
            let free = room - extent(Metrics.tabMinWidth)
            let expected = min(Metrics.tabWidth, Metrics.tabMinWidth + max(0, free / CGFloat(loose.count)))
            XCTAssertEqual(width, expected, accuracy: 0.001)
            XCTAssertEqual(items.sizing.content(at: width), extent(width), accuracy: 0.001)
            let steps = items.steps(loose, each: width)
            XCTAssertEqual(steps.reduce(0, +), extent(width) - fixed + CGFloat(steps.count) * Metrics.tabGap, accuracy: 0.001)
        }
    }
}
