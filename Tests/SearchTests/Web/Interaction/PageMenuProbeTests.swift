import AppKit
import WebKit
import XCTest
@testable import Search

@MainActor
final class PageMenuProbeTests: WindowTestCase {
    func testOnlyTheRequestedPageConsumesItsNextMenu() throws {
        _ = NSApplication.shared
        let services = testWindows.pageServices
        let page = PageView(surface: services.surface, frame: .zero, configuration: services.configuration())
        let other = PageView(surface: services.surface, frame: .zero, configuration: services.configuration())
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let request = PageMenuProbe(choice: "")
        page.menuState.probe = request
        let menu = NSMenu()
        menu.addItem(withTitle: "First", action: nil, keyEquivalent: "")
        other.preparePageMenu(NSMenu(), with: click)
        XCTAssertTrue(request.titles.isEmpty)
        XCTAssertTrue(page.menuState.probe === request)
        page.preparePageMenu(menu, with: click)
        XCTAssertTrue(request.titles.contains("First"))
        XCTAssertNil(page.menuState.probe)
        page.preparePageMenu(NSMenu(), with: click)
        XCTAssertTrue(request.titles.contains("First"))
    }

    func testTimeoutCannotClearANewerRequestOrLeaveAnActionBehind() {
        var state = PageMenuState()
        var earlier: PageMenuProbe? = PageMenuProbe(choice: "One")
        state.probe = earlier
        var later: PageMenuProbe? = PageMenuProbe(choice: "Two")
        state.probe = later
        earlier = nil
        XCTAssertEqual(state.probe?.choice, "Two")
        later = nil
        XCTAssertNil(state.probe)
    }
}
