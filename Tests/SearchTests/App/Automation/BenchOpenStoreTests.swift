import AppKit
import XCTest
@testable import Search

/// A tab the bench opens is signed in as its own window is, not as the
/// window last in front: the bench opens into the first window, or the
/// one `--window N` names, without bringing it forward, so the space in
/// front can belong to another profile. No window is shown: the browser
/// here has none.
@MainActor
final class BenchOpenStoreTests: StoredPageTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testABenchTabUsesItsWindowsProfileStore() throws {
        _ = NSApplication.shared
        let work = testWindows.directory.profiles.add(named: "Bench Store Work")
        stores.reserve(work.id)
        defer { testWindows.directory.profiles.delete(work.id) }
        let current = testWindows.directory.current
        defer { testWindows.directory.current = current }
        let browser = testWindows.makeWindow(record: WindowRecord(space: work.home))
        defer { browser.closeAll() }
        XCTAssertEqual(browser.profileID, work.id)
        // A Personal window was the last one in front.
        testWindows.directory.current = Space.firstID

        let tab = browser.benchOpen(try XCTUnwrap(URL(string: "about:blank")))
        defer { tab.close() }
        XCTAssertEqual(tab.web.configuration.websiteDataStore.identifier, work.id,
                       "the tab takes its window's profile store, not Personal's")
    }
}
