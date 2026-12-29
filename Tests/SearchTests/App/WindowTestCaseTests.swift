import XCTest
@testable import Search

/// Mutate the same preference and defaults key in both cases. Either
/// execution order exposes a registry escaping its test.
@MainActor
final class WindowTestCaseTests: WindowTestCase {
    func testFirstWindowUsesEmptyStores() { exercise("first") }

    func testSecondWindowUsesEmptyStores() { exercise("second") }

    private func exercise(_ title: String) {
        let windows = testWindows
        XCTAssertTrue(windows === testWindows)
        XCTAssertTrue(windows.all.isEmpty)
        XCTAssertFalse(windows.preferences.asksBeforeFilling)
        let first = windows.makeWindow(record: WindowRecord())
        let second = testWindows.makeWindow(record: WindowRecord())
        defer { first.closeAll(); second.closeAll() }
        XCTAssertNil(first.defaults.string(forKey: "test.label"))
        first.defaults.set(title, forKey: "test.label")
        first.prefs.asksBeforeFilling = true
        XCTAssertEqual(second.defaults.string(forKey: "test.label"), title)
        XCTAssertTrue(second.prefs.asksBeforeFilling)
    }
}
