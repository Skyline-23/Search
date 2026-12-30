import AppKit
import WebKit
import XCTest
@testable import Search

/// #1910: an agent's page in the room off every screen (PageRoom) counts
/// as seen, so its animation frames run and a UI that fades in shows; out
/// of the room it is as any page again. The room is the app's own window,
/// borderless and far off every screen, never key.
@MainActor
final class PageRoomSeenTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testRegistriesOnlyCreateAndMoveTheirOwnOffscreenWindows() {
        _ = NSApplication.shared
        let first = testWindows.automation.room
        let other = isolatedWindows()
        let second = other.automation.room
        XCTAssertNil(first.window)
        XCTAssertNil(second.window)
        let room = showPageRoom()
        XCTAssertTrue(PageRoom.contains(room))
        XCTAssertFalse(PageRoom.contains(nil))
        XCTAssertNil(second.window)
        let another = second.made()
        defer { another.orderOut(nil) }
        XCTAssertFalse(another === room)
        let aside = NSPoint(x: -19900, y: -19900)
        room.setFrameOrigin(aside)
        another.setFrameOrigin(aside)
        first.putBack()
        XCTAssertEqual(room.frame.origin, PageRoom.far)
        XCTAssertEqual(another.frame.origin, aside)
    }

    func testReleasingARoomUnregistersItAndOrdersOutItsWindow() async {
        _ = NSApplication.shared
        weak var reference: PageRoom?
        let window: NSWindow
        do {
            let room = PageRoom()
            reference = room
            window = room.made()
        }
        XCTAssertNil(reference)
        // A retained WebKit view must not leave a visible window behind.
        await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
        XCTAssertFalse(window.isVisible)
    }

    private func visibility(_ web: WKWebView) async throws -> String {
        try await web.evaluateJavaScript("document.visibilityState") as? String ?? "?"
    }

    func testAPageInTheRoomIsSeenAndOutOfItIsNot() async throws {
        _ = NSApplication.shared
        let room = showPageRoom()
        let page = PageView(surface: testWindows.pageServices.surface, frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: WKWebViewConfiguration())
        room.contentView?.addSubview(page)
        defer { page.removeFromSuperview() }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let inRoom = try await visibility(page)
        XCTAssertEqual(inRoom, "visible")
        page.removeFromSuperview()
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let out = try await visibility(page)
        XCTAssertEqual(out, "hidden")
    }
}
