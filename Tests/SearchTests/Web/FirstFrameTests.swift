import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class FirstFrameTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() { _ = NSApplication.shared }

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
