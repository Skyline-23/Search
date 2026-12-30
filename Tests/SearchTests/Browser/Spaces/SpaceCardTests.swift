import AppKit
import XCTest
@testable import Search

@MainActor
final class SpaceCardTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// ⌃1–⌃9 or the dot menu, with the card for a new space up: the card goes,
    /// and what it was asked to do with the space it would have made goes too.
    func testGoingToAnotherSpacePutsTheNewSpaceCardAway() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let browser = testWindows.makeWindow(record: WindowRecord())
        let oldUsesSpaces = browser.prefs.usesSpaces
        let oldSpaces = browser.spaces
        defer {
            browser.closeAll()
            browser.prefs.usesSpaces = oldUsesSpaces
            browser.spaces = oldSpaces
        }
        browser.prefs.usesSpaces = true
        let first = browser.spaceID
        let second = UUID()
        browser.spaces = [Space(id: first, name: "First", colour: 0),
                          Space(id: second, name: "Second", colour: 1)]
        browser.closeAll()
        browser.showRow([], active: nil, blank: true)

        browser.spaceMotion.creation = SpaceCreation(.tab(UUID()))
        weak var stale: SpaceCreation?
        stale = browser.spaceMotion.creation
        XCTAssertNotNil(stale)
        browser.makingSpace = true
        browser.switchSpace(to: second)
        XCTAssertEqual(browser.spaceID, second)
        XCTAssertFalse(browser.makingSpace)
        XCTAssertNil(browser.spaceMotion.creation)

        // A later Create makes the space and goes there, as a fresh one does.
        browser.addSpace(named: "Third")
        let third = browser.spaces.last!
        XCTAssertEqual(third.name, "Third")
        XCTAssertEqual(browser.spaceID, third.id)
        XCTAssertNil(stale)

        // The space the card was made from, chosen again, puts the card away too.
        browser.makingSpace = true
        browser.switchSpace(to: third.id)
        XCTAssertEqual(browser.spaceID, third.id)
        XCTAssertFalse(browser.makingSpace)
    }

    private func window() -> Browser {
        let browser = libraryWindow()
        browser.prefs.usesSpaces = true
        browser.prefs.newTabEveryTime = true
        browser.prefs.sidebar = true
        browser.prefs.listsPins = true
        browser.prefs.pinFolders = true
        return browser
    }

    func testCreatingForABackgroundTabFollowsThatTabOnce() throws {
        let browser = window()
        let moved = browser.newTab()
        let kept = browser.newTab()
        let original = browser.spaceID
        browser.spaceMotion.creation = SpaceCreation(.tab(moved.id))
        browser.addSpace(named: "Destination")
        let destination = try XCTUnwrap(browser.spaces.last)
        XCTAssertEqual(browser.spaceID, destination.id)
        XCTAssertTrue(browser.tabs.contains { $0.id == moved.id })
        XCTAssertTrue(browser.parked[original]?.tabs.contains { $0.id == kept.id } == true)
        XCTAssertNil(browser.spaceMotion.creation)
        browser.addSpace(named: "Next")
        XCTAssertEqual(browser.spaces.last?.id, browser.spaceID)
        XCTAssertFalse(browser.tabs.contains { $0.id == moved.id })
    }

    func testSelectedTabsStayTogetherInTheNewSpace() {
        let browser = window()
        let first = browser.newTab()
        let second = browser.newTab()
        let kept = browser.newTab()
        browser.spaceMotion.creation = SpaceCreation(.selection([first.id, second.id]))
        browser.addSpace(named: "Selection")
        XCTAssertEqual(browser.spaceID, browser.spaces.last?.id)
        XCTAssertEqual(browser.tabs.filter { $0.id != kept.id }.map(\.id), [first.id, second.id])
        XCTAssertFalse(browser.tabs.contains { $0.id == kept.id })
    }

    func testCreatingForAPinFolderMovesItsTree() throws {
        let browser = window()
        XCTAssertTrue(browser.prefs.showsPinFolders)
        let original = browser.spaceID
        let folder = try XCTUnwrap(browser.newPinFolder(named: "A", rename: false))
        let child = try XCTUnwrap(browser.newPinFolder(named: "B", in: folder, rename: false))
        browser.spaceMotion.creation = SpaceCreation(.pinFolder(folder))
        browser.addSpace(named: "Folder")
        XCTAssertEqual(browser.spaceID, browser.spaces.last?.id)
        XCTAssertEqual(Set(browser.pinFolders.map(\.id)), [folder, child])
        XCTAssertTrue(browser.windows.pins.folders(original).isEmpty)
    }

    func testDismissingFolderConversionRetainsTheBookmarkAndReleasesTheRequest() {
        let browser = window()
        let folder = browser.bookmarks.insert(.folder("Read", []), into: nil)
        browser.spaceFromFolder = folder
        browser.spaceMotion.creation = SpaceCreation(.bookmarks(folder.id, links: []))
        browser.makingSpace = true
        weak var request: SpaceCreation?
        request = browser.spaceMotion.creation
        XCTAssertNotNil(request)
        browser.makingSpace = false
        XCTAssertNil(request)
        XCTAssertNil(browser.spaceFromFolder)
        browser.addSpace(named: "Unrelated")
        XCTAssertNotNil(browser.bookmarks.bookmark(folder.id))
    }
}
