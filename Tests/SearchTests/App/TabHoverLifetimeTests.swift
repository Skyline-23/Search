import AppKit
import XCTest
@testable import Search

@MainActor
final class TabHoverLifetimeTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testClosingStripTabsAndAPinLeavesOnlyTheSurvivingPill() async throws {
        try await check(sidebar: false)
    }

    func testClosingColumnRowsAndAPinLeavesOnlyTheSurvivingRow() async throws {
        try await check(sidebar: true)
    }

    func testClosingIconTilesAndAPinLeavesOnlyTheSurvivingTile() async throws {
        try await check(sidebar: true, icons: true)
    }

    func testClosingIconsWithTitlesDoesNotKeepTheirLabelsOrPills() async throws {
        try await check(sidebar: true, icons: true, opened: true)
    }

    private struct Row {
        let id: Tab.ID
        weak var tab: Tab?

        @MainActor init(_ tab: Tab) {
            id = tab.id
            self.tab = tab
        }
    }

    /// Keep the window and its original tab alive. A resize or another
    /// insertion would start a layout and hide the retained rows.
    private func check(sidebar: Bool, icons: Bool = false, opened: Bool = false) async throws {
        _ = NSApplication.shared
        let windows = isolatedWindows()
        windows.preferences.sidebar = sidebar
        windows.preferences.sideIcons = icons
        windows.preferences.iconsOpened = opened
        windows.preferences.openedIconPills = opened
        windows.preferences.instantMotion = false
        windows.preferences.motion.testReduceMotion = false
        let browser = windows.makeWindow(record: WindowRecord())
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1180, height: 780),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.contentView = windows.host(for: browser)
        browser.window = window
        windows.register(browser)
        defer { windows.discard(browser) }
        window.alphaValue = 0
        window.orderBack(nil)
        if !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) { window.alphaValue = 1 }

        let bench = windows.automation.bench
        let hovers = sidebar ? bench.hoverRows : bench.hoverPills
        let kept = try XCTUnwrap(browser.active?.id)
        let rows = (0..<3).map { index in
            let tab = Tab(services: browser.pageServices, space: browser.spaceID)
            browser.prepare(tab)
            browser.insert(tab, at: browser.tabs.count)
            if index == 0 { browser.pin(tab) }
            if index != 1 { tab.muted = true }
            return Row(tab)
        }
        let loose = rows.dropFirst()
        for _ in 0..<100 where hovers[kept] == nil || loose.contains(where: { hovers[$0.id] == nil }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(hovers[kept])
        for row in loose { XCTAssertNotNil(hovers[row.id]) }
        XCTAssertNotNil(rows[0].tab?.pin)
        hovers[rows[1].id]?.send(true)
        try autoreleasepool {
            for row in rows {
                let tab = try XCTUnwrap(row.tab)
                if tab.pin == nil { browser.close(tab) } else { browser.deletePin(tab) }
            }
        }
        XCTAssertEqual(browser.tabs.map(\.id), [kept])
        for _ in 0..<100 where rows.contains(where: { $0.tab != nil || hovers[$0.id] != nil }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        for (index, row) in rows.enumerated() {
            XCTAssertNil(row.tab, "Closed tab \(index)")
            XCTAssertNil(hovers[row.id])
        }
        XCTAssertNotNil(hovers[kept])
    }
}
