import Combine
import AppKit
import XCTest
@testable import Search

@MainActor
final class BookmarkAllTabsTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testSavesTheWindowTabsInOrderInTheChosenFolder() throws {
        _ = NSApplication.shared
        let profile = testWindows.directory.profiles.add(named: "Work")
        defer { testWindows.directory.profiles.delete(profile.id) }
        let browser = testWindows.makeWindow(record: WindowRecord(space: profile.home))
        let prefs = browser.prefs
        let previous = (prefs.privateTabsInSeparateWindow, prefs.newTabPlace)
        prefs.privateTabsInSeparateWindow = false
        prefs.newTabPlace = .end
        defer {
            (prefs.privateTabsInSeparateWindow, prefs.newTabPlace) = previous
            browser.closeAll()
        }

        let one = try XCTUnwrap(URL(string: "https://example.com/one"))
        let two = try XCTUnwrap(URL(string: "https://example.com/two"))
        let privateURL = try XCTUnwrap(URL(string: "https://example.com/private"))
        let first = browser.newTab()
        first.restore(url: one, title: "First")
        browser.newTab().restore(url: two, title: "Second")
        browser.newTab().restore(url: one, title: "First again")
        browser.show(InternalPage(.history))
        browser.newTab()
        browser.newShyTab().restore(url: privateURL, title: "Private")

        let books = browser.bookmarks
        let personal = testWindows.directory.libraries.bookmarks(Profile.personalID)
        let personalBefore = personal.roots
        let reading = books.insert(.folder("Reading", []), into: nil)
        let existing = books.insert(.site("Already bookmarked", one), into: nil)
        let save = PassthroughSubject<(String, Bookmark.ID?), Never>()

        XCTAssertTrue(browser.canBookmarkAllTabs)
        browser.bookmarkAllTabs { count, roots in
            XCTAssertEqual(count, 3)
            XCTAssertEqual(roots, [reading, existing])
            return save.eraseToAnyPublisher()
        }
        XCTAssertEqual(books.roots, [reading, existing])

        // The saved pages are those present when the menu command was used.
        first.restore(url: two, title: "Changed")
        save.send(("Window Tabs", reading.id))
        save.send(("Ignored", nil))
        XCTAssertEqual(browser.windows.questions.replies.count, 0)

        let folder = try XCTUnwrap(books.bookmark(reading.id)?.children?.first)
        XCTAssertEqual(folder.title, "Window Tabs")
        XCTAssertEqual(folder.children?.map(\.title), ["First", "Second", "First again"])
        XCTAssertEqual(folder.children?.compactMap(\.address), [one, two, one])
        XCTAssertEqual(books.bookmark(existing.id), existing)
        XCTAssertNil(books.parent(of: existing.id))
        XCTAssertEqual(personal.roots, personalBefore)
    }

    func testDoesNotAskWithoutPagesAndDoesNotWriteWhenCancelled() throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let before = browser.bookmarks.roots

        XCTAssertFalse(browser.canBookmarkAllTabs)
        browser.bookmarkAllTabs { _, _ in
            XCTFail("An empty window has no tabs to bookmark")
            return Empty().eraseToAnyPublisher()
        }

        browser.newTab().restore(url: try XCTUnwrap(URL(string: "https://example.com/")), title: "Home")
        var asked = false
        browser.bookmarkAllTabs { count, _ in
            asked = true
            XCTAssertEqual(count, 1)
            return Empty().eraseToAnyPublisher()
        }
        XCTAssertTrue(asked)
        XCTAssertEqual(browser.bookmarks.roots, before)
    }
}
