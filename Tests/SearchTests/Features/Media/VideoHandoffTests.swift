import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class VideoHandoffTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testTheFirstAcceptedFrameStopsTheRemainingRequests() async throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = browser.newTab()
        let handoff = VideoHandoff(in: browser, from: tab, quietly: false, otherwise: nil, spaceRequest: nil)
        defer { handoff.finish() }
        let view = handoff.page
        let frames: [WKFrameInfo?] = [nil, nil, nil, nil]
        func run(_ replies: String) async throws -> (NativePiP.Selection, Int) {
            _ = try await view.evaluateJavaScript("window.probes = 0", in: nil, contentWorld: Web.world)
            let script = "(\(replies))[window.probes++]"
            let selection = NativePiP.select(for: handoff, frames: frames, script: script)
            let first = await selection.values.first(where: { _ in true })
            let count = try await view.evaluateJavaScript("window.probes", in: nil, contentWorld: Web.world)
            return try (XCTUnwrap(first), XCTUnwrap(count as? Int))
        }
        let (entered, two) = try await run("['refused', 'in', 'out', null]")
        guard case .entered = entered else { return XCTFail("A later frame accepted") }
        XCTAssertEqual(two, 2)
        let (exited, one) = try await run("['out', 'in', null, null]")
        guard case .exited = exited else { return XCTFail("A toggle should exit") }
        XCTAssertEqual(one, 1)
        let (refused, all) = try await run("[null, 'refused', null, null]")
        guard case .refused = refused else { return XCTFail("The rejection should win over misses") }
        XCTAssertEqual(all, 4)
        let (missing, _) = try await run("[]")
        guard case .absent = missing else { return XCTFail("No frame answered") }
        tab.didCommit()
        let (_, stale) = try await run("['in']")
        XCTAssertEqual(stale, 0, "An old request cannot touch the new document")
    }

    func testOverlappingHandoffsReleaseTheirOwnRowsAndSpaceRequests() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = browser.newTab()
        let id = try XCTUnwrap(browser.spaceFloat.begin())
        let first = VideoHandoff(in: browser, from: tab, quietly: true, otherwise: nil, spaceRequest: id)
        let second = VideoHandoff(in: browser, from: tab, quietly: true, otherwise: nil, spaceRequest: nil)
        XCTAssertTrue(first.current === tab)
        second.cancel()
        second.cancel()
        XCTAssertEqual(browser.spaceFloat.pending, id)
        XCTAssertTrue(browser.playback.holds.held(tab.id))
        tab.didCommit()
        XCTAssertNil(first.current)
        first.cancel()
        XCTAssertNil(browser.spaceFloat.pending)
        XCTAssertFalse(browser.playback.holds.held(tab.id))
    }

    func testCancellingAnUnansweredRequestEndsTheHandoff() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = browser.newTab()
        tab.hold(try XCTUnwrap(URL(string: "https://player.example/")))
        let request = try XCTUnwrap(browser.spaceFloat.begin())
        browser.picture(tab, quietly: true, spaceRequest: request)
        XCTAssertTrue(browser.playback.holds.held(tab.id))
        browser.pageReads.cancelAll()
        XCTAssertNil(browser.spaceFloat.pending)
        XCTAssertFalse(browser.playback.holds.held(tab.id))
    }
}
