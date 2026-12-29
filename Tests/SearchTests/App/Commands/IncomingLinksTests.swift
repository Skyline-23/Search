import AppKit
import XCTest
@testable import Search

@MainActor
final class IncomingLinksTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testActivationAndLaunchBelongToOneApplication() {
        let a = isolatedWindows()
        let b = isolatedWindows()
        let first = NotificationCenter()
        let second = NotificationCenter()
        let app = NSApplication.shared
        a.linkActivation.watch(app, center: first)
        b.linkActivation.watch(app, center: second)
        a.linkActivation.didLaunch()
        first.post(name: NSApplication.didUnhideNotification, object: app)
        second.post(name: NSApplication.didBecomeActiveNotification, object: app)
        XCTAssertTrue(a.linkActivation.launched)
        XCTAssertNotNil(a.linkActivation.shownAt)
        XCTAssertNil(a.linkActivation.activatedAt)
        XCTAssertFalse(b.linkActivation.launched)
        XCTAssertNil(b.linkActivation.shownAt)
        XCTAssertNotNil(b.linkActivation.activatedAt)

        b.linkActivation.watch(app, center: first)
        second.post(name: NSApplication.didUnhideNotification, object: app)
        XCTAssertNil(b.linkActivation.shownAt)
        first.post(name: NSApplication.didUnhideNotification, object: app)
        XCTAssertNotNil(b.linkActivation.shownAt)
    }

    func testOnlyTheFirstWindowTakesTheQueuedLinksInTheirOriginalOrder() throws {
        let a = isolatedWindows(), b = isolatedWindows()
        let first = try XCTUnwrap(URL(string: "https://example.test/first"))
        let second = try XCTUnwrap(URL(string: "https://example.test/second"))
        XCTAssertFalse(a.incomingLinks.receive(first))
        XCTAssertTrue(a.incomingLinks.requestFirstScene())
        XCTAssertFalse(a.incomingLinks.receive(second))
        XCTAssertFalse(a.incomingLinks.requestFirstScene())
        XCTAssertFalse(b.incomingLinks.receive(second))
        XCTAssertTrue(b.incomingLinks.requestFirstScene())
        XCTAssertEqual(b.incomingLinks.start(in: b), [second])
        XCTAssertFalse(b.incomingLinks.needsWindow)
        XCTAssertTrue(a.incomingLinks.needsWindow)
        XCTAssertEqual(a.incomingLinks.start(in: a), [first, second])
        XCTAssertEqual(a.incomingLinks.start(in: a), [])
        XCTAssertFalse(a.incomingLinks.requestFirstScene())
    }
}
