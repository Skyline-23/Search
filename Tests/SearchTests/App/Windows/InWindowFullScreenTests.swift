import WebKit
import XCTest
@testable import Search

@MainActor
final class InWindowFullScreenTests: XCTestCase {
    func testExistingPagesFollowOnlyTheirOwnFullScreenSetting() throws {
        try XCTSkipUnless(InWindowFullScreen.available)
        _ = NSApplication.shared
        let a = isolatedWindows(), b = isolatedWindows()
        let first = a.pageServices, second = b.pageServices
        let one = PageView(surface: first.surface, frame: .zero, configuration: first.configuration(shy: true))
        let two = PageView(surface: second.surface, frame: .zero, configuration: second.configuration(shy: true))
        a.preferences.fullScreenInWindow = true
        XCTAssertNotNil(one.fullScreenClient)
        XCTAssertNil(two.fullScreenClient)
        b.preferences.fullScreenInWindow = true
        a.preferences.fullScreenInWindow = false
        XCTAssertNil(one.fullScreenClient)
        XCTAssertNotNil(two.fullScreenClient)
        b.preferences.fullScreenInWindow = false
        XCTAssertNil(two.fullScreenClient)
    }

    func testAvailableOnCurrentMac() {
        _ = InWindowFullScreen.available
    }

    func testKeyMatchesSettingsRow() {
        XCTAssertEqual(InWindowFullScreen.key, "fullscreen.inWindow")
    }
}