import AppKit
import XCTest
@testable import Search

@MainActor
final class TabArrangementTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// Compare against the fields and ordering used before the move
    /// stopped serializing UUIDs on the main actor.
    private func original(_ browser: Browser) -> [String] {
        [browser.spaceID.uuidString] + browser.tabs.map {
            "\($0.id)/\($0.groupID?.uuidString ?? "")/\($0.pinFolder?.uuidString ?? "")"
        } + browser.tabGroups.map { "\($0.id)/\($0.collapsed)" }
            + browser.pinFolders.map { "\($0.id)/\($0.parent?.uuidString ?? "")/\($0.afterPin?.uuidString ?? "")" }
            + browser.splits.map { split in
                "\(split.id)/\(split.axis.rawValue)/\(split.tabs.map(\.uuidString).joined(separator: ","))"
                    + "/\(split.lanes)/\(split.sizes)/\(split.across)/\(split.focused?.uuidString ?? "")"
            }
    }

    func testTheSameMutationsInvalidateTheMove() {
        _ = NSApplication.shared
        let app = isolatedWindows()
        let browser = app.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        while browser.tabs.count < 10 { browser.insert(Tab(services: browser.pageServices), at: browser.tabs.count) }
        let group = TabGroup(id: UUID(), name: "Work", collapsed: false)
        browser.tabGroups = [group]
        browser.splits = [TabSplit(left: browser.tabs[0].id, right: browser.tabs[1].id)]
        var folder = PinFolder(id: UUID(), name: "News")
        app.pins.setFolders(browser.spaceID, [folder], from: browser)
        var changes = 0
        for i in 0..<240 {
            let before = TabArrangement(browser)
            let old = original(browser)
            let tab = browser.tabs[i % browser.tabs.count]
            switch i % 12 {
            case 0: browser.activeID = tab.id
            case 1: tab.listed.toggle()
            case 2: browser.tabGroups[0].name += "."
            case 3: browser.tabGroups[0].collapsed.toggle()
            case 4: tab.groupID = tab.groupID == nil ? group.id : nil
            case 5: tab.pinFolder = tab.pinFolder == nil ? folder.id : nil
            case 6: browser.splits[0].focused = browser.splits[0].focused == nil ? browser.tabs[0].id : nil
            case 7: browser.splits[0].sizes = [Double(i + 1) / 250, 1 - Double(i + 1) / 250]
            case 8: browser.splits[0].axis = browser.splits[0].axis == .vertical ? .horizontal : .vertical
            case 9, 10:
                if i.isMultiple(of: 2) { folder.name += "." } else { folder.afterPin = UUID() }
                app.pins.setFolders(browser.spaceID, [folder], from: browser)
            default: browser.rearrangeTabs(Array(browser.tabs.reversed()))
            }
            let same = old == original(browser)
            if !same { changes += 1 }
            XCTAssertEqual(before.matches(browser), same, "mutation \(i)")
        }
        XCTAssertGreaterThan(changes, 110)
        XCTAssertLessThan(changes, 200)
    }
}
