import AppKit
import Combine
import EventDelivery
import XCTest
@testable import Search

@MainActor
final class FirstFrameTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
    }

    func testCreatingAHeldViewDoesNotPublishTheInitialValueDuringLayout() throws {
        let tab = Tab(services: testWindows.pageServices, space: Space.firstID)
        defer { tab.close() }
        var reports: [Bool] = []
        let watch = tab.$painted.dropFirst().sink { reports.append($0) }
        defer { watch.cancel() }
        let view = tab.web
        XCTAssertEqual(tab.painted, !view.unpainted)
        if view.unpainted {
            XCTAssertTrue(reports.isEmpty)
            view.emit(.firstFrame)
        }
        XCTAssertTrue(tab.painted)
        XCTAssertEqual(reports, [true])
    }

    func testLateMeasurementDoesNotLeaveThePageHiddenOrPublishTwice() async throws {
        let tab = Tab(services: testWindows.pageServices, space: Space.firstID)
        defer { tab.close() }
        let view = tab.web
        try XCTSkipUnless(view.unpainted, "This WebKit does not expose first frame notifications")
        let queries = OneShotSubscriptions()
        let measurement = PassthroughSubject<Void, Never>()
        let result = queries.start(measurement, cancelled: ())
        let shown = expectation(description: "bounded first presentation")
        var frames = 0
        let watch = view.events.sink { event in
            if case .firstFrame = event {
                frames += 1
                shown.fulfill()
            }
        }
        defer { watch.cancel() }
        view.showFirstFrame(after: result)
        view.showFirstFrame()
        XCTAssertTrue(view.unpainted)
        await fulfillment(of: [shown], timeout: 5)
        XCTAssertFalse(view.unpainted)
        XCTAssertEqual(queries.count, 1, "showing the first frame cannot cancel the look")
        measurement.send(())
        XCTAssertEqual(queries.count, 0)
        view.showFirstFrame(after: result)
        XCTAssertEqual(frames, 1)
    }

    func testACompletedLookCanPresentWithoutWaitingForAnotherRenderingEvent() async throws {
        let tab = Tab(services: testWindows.pageServices, space: Space.firstID)
        defer { tab.close() }
        let view = tab.web
        try XCTSkipUnless(view.unpainted, "This WebKit does not expose first frame notifications")
        let shown = expectation(description: "painted after the completed first look")
        let watch = tab.$painted.filter { $0 }.sink { _ in shown.fulfill() }
        defer { watch.cancel() }
        view.showFirstFrame(after: Future { $0(.success(())) })
        await fulfillment(of: [shown], timeout: 5)
        XCTAssertFalse(view.unpainted)
        XCTAssertTrue(tab.painted)
    }

    func testAFrameFromASleepingPageCannotRevealItsReplacement() throws {
        let tab = Tab(services: testWindows.pageServices, space: Space.firstID)
        defer { tab.close() }
        tab.restore(url: try XCTUnwrap(URL(string: "https://frame.example.test/")), title: "Frame")
        let old = tab.web
        XCTAssertTrue(old.surfaceOwner === tab)
        tab.sleep(picture: nil)
        XCTAssertNil(tab.built)
        let replacement = tab.web
        XCTAssertFalse(replacement === old)
        var reports: [Bool] = []
        let watch = tab.$painted.dropFirst().sink { reports.append($0) }
        defer { watch.cancel() }
        XCTAssertNil(old.surfaceOwner)
        old.emit(.firstFrame)
        XCTAssertTrue(reports.isEmpty)
        XCTAssertEqual(tab.painted, !replacement.unpainted)
        if replacement.unpainted {
            replacement.emit(.firstFrame)
            XCTAssertEqual(reports, [true])
        }
        XCTAssertTrue(tab.painted)
    }
}
