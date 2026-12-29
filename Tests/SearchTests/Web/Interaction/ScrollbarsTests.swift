import AppKit
import Combine
import XCTest
@testable import Search

/// Fade scroll bars when scrolling stops: on, AppKit — and through it WebKit —
/// is told Search prefers overlay scroll bars; off, the Mac's own answer.
@MainActor
final class ScrollbarsTests: XCTestCase {
    func testOverlayOnlyWhileOn() {
        let prefs = isolatedPreferences()
        let adapter = Scrollbars()
        adapter.follow(prefs.$scrollbarsFade)
        defer { withExtendedLifetime(adapter) {} }
        let mac = NSScroller.preferredScrollerStyle
        prefs.scrollbarsFade = true
        XCTAssertEqual(NSScroller.preferredScrollerStyle, .overlay)
        prefs.scrollbarsFade = false
        XCTAssertEqual(NSScroller.preferredScrollerStyle, mac, "Off: the Mac's answer again")
    }

    func testChangeIsAnnounced() {
        let prefs = isolatedPreferences()
        let adapter = Scrollbars()
        adapter.follow(prefs.$scrollbarsFade)
        defer { withExtendedLifetime(adapter) {} }
        let heard = expectation(forNotification: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        prefs.scrollbarsFade = true
        wait(for: [heard], timeout: 1)
    }

    func testOnlyTheAttachedPreferenceChangesAppKitAndReleaseRestoresIt() throws {
        let selector = #selector(getter: NSScroller.preferredScrollerStyle)
        let method = try XCTUnwrap(class_getClassMethod(NSScroller.self, selector))
        func implementation() -> UInt { unsafeBitCast(method_getImplementation(method), to: UInt.self) }
        let original = implementation()
        let first = isolatedPreferences(), other = isolatedPreferences()
        let mac = NSScroller.preferredScrollerStyle
        let changed = NSScroller.preferredScrollerStyleDidChangeNotification
        var changes = 0
        let observation = NotificationCenter.default.publisher(for: changed).sink { _ in changes += 1 }
        defer { observation.cancel() }
        var adapter: Scrollbars? = Scrollbars()
        adapter?.follow(first.$scrollbarsFade)
        other.scrollbarsFade = true
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(implementation(), original)
        first.scrollbarsFade = true
        first.scrollbarsFade = true
        XCTAssertEqual(changes, 1)
        XCTAssertNotEqual(implementation(), original)
        adapter = nil
        XCTAssertEqual(implementation(), original)
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(NSScroller.preferredScrollerStyle, mac)
        first.scrollbarsFade = false
        XCTAssertEqual(changes, 2)
    }

    func testOffByDefault() {
        let store = UserDefaults(suiteName: "scrollbars-\(UUID().uuidString)")!
        XCTAssertFalse(store.bool(forKey: "scrollbars.fade"))
        XCTAssertNotNil(SettingsIndex.items.first { $0.id == "scrollbars.fade" })
    }
}
