import XCTest
@testable import DevToolsFull

final class PanelDefaultsTests: XCTestCase {
    @MainActor
    func testToolPreferencesRestoreOnlyInsideTheirOwnHost() {
        let first = DevMemoryDefaults()
        let second = DevMemoryDefaults()
        let left = DeveloperTools(defaults: first, owner: nil)
        let right = DeveloperTools(defaults: second, owner: nil)
        left.shell.scale = 1.25
        left.shell.drawerOpen = true
        left.shell.numberKeysSwitchPanels = true
        left.theme.theme = .dark
        left.reloads.enabled = true

        XCTAssertEqual(right.shell.scale, 1)
        XCTAssertFalse(right.shell.drawerOpen)
        XCTAssertFalse(right.shell.numberKeysSwitchPanels)
        XCTAssertEqual(right.theme.theme, .system)
        XCTAssertFalse(right.reloads.enabled)
        XCTAssertFalse(left.recorder === right.recorder)
        XCTAssertFalse(left.shortcuts === right.shortcuts)
        XCTAssertFalse(left.sheets === right.sheets)

        let restored = DeveloperTools(defaults: first, owner: nil)
        XCTAssertEqual(restored.shell.scale, 1.25)
        XCTAssertTrue(restored.shell.drawerOpen)
        XCTAssertTrue(restored.shell.numberKeysSwitchPanels)
        XCTAssertEqual(restored.theme.theme, .dark)
        XCTAssertTrue(restored.reloads.enabled)
    }
}
