import XCTest
@testable import Search

/// Roomier tabs › Bigger pinned squares (idea 1484): on by default, so the
/// squares grow with roomy rows as in 1.0.23 (idea 1383); off, roomy rows
/// keep the usual squares.
@MainActor
final class RoomySquaresTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testSquareForRoomyAndSquares() {
        XCTAssertEqual(SideBar.square(roomy: false, squares: false), 34)
        XCTAssertEqual(SideBar.square(roomy: false, squares: true), 34)
        XCTAssertEqual(SideBar.square(roomy: true, squares: false), 34)
        XCTAssertEqual(SideBar.square(roomy: true, squares: true), 44)
    }

    func testThePrefsGiveTheSquare() {
        let store = isolatedSettings()
        let prefs = isolatedPreferences(store: store)
        XCTAssertTrue(prefs.roomySquares, "no line: on")
        XCTAssertNil(store.object(forKey: "sidebar.roomy.squares"), "nothing written for the default")
        for roomy in [false, true] {
            for squares in [false, true] {
                prefs.roomyTabs = roomy
                prefs.roomySquares = squares
                XCTAssertEqual(prefs.pinSquare, roomy && squares ? 44 : 34, "roomy \(roomy), squares \(squares)")
            }
        }
        // Read again from the file, a missing line puts it back on.
        store.removeObject(forKey: "sidebar.roomy.squares")
        prefs.reread()
        XCTAssertTrue(prefs.roomySquares)
        store.set(false, forKey: "sidebar.roomy.squares")
        XCTAssertFalse(isolatedPreferences(store: store).roomySquares)
    }

    func testALineInsideRoomierTabsOnlyWhileItIsOn() throws {
        let line = try XCTUnwrap(SettingsIndex.item("sidebar.roomy.squares"))
        XCTAssertEqual(line.within, "sidebar.roomy")
        XCTAssertFalse(SettingsIndex.drawn.contains { $0.id == line.id }, "a line, not a row")
        XCTAssertTrue(SettingsIndex.find("pinned squares").contains { $0.id == line.id })
        let prefs = isolatedPreferences()
        prefs.sidebar = true
        prefs.sideIcons = false
        prefs.roomyTabs = false
        XCTAssertFalse(SettingsIndex.applies(line, prefs))
        let row = try XCTUnwrap(SettingsIndex.item("sidebar.roomy"))
        XCTAssertTrue(SettingsIndex.applies(row, prefs), "the row counts by its own switch")
        prefs.roomyTabs = true
        XCTAssertTrue(SettingsIndex.applies(line, prefs))
    }
}
