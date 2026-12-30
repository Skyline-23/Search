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

    private func firstValue<Value>(_ publisher: AnyPublisher<Value, Never>) async -> Value? {
        var first: Value?
        var observation: AnyCancellable?
        defer { observation?.cancel() }
        await withCheckedContinuation { done in
            observation = publisher.first().sink(receiveCompletion: { _ in done.resume() },
                                                 receiveValue: { first = $0 })
        }
        return first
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
            let first = await firstValue(selection)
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

    private func readyVideo(in tab: Tab) async throws -> PageView {
        let web = tab.web
        web.frame = CGRect(x: 0, y: 0, width: 640, height: 360)
        // One ready frame without playing audio or opening a player window.
        let ready = """
        (() => {
          const video = document.createElement('video');
          video.style.cssText = 'width:640px;height:360px';
          Object.defineProperties(video, {
            paused:{value:false}, readyState:{value:4}, videoWidth:{value:640}, videoHeight:{value:360}
          });
          document.body.appendChild(video);
          window.isolatedOnce = false;
          new MutationObserver(changes => { window.isolatedOnce = true; })
            .observe(video, {attributes:true, attributeFilter:['data-office-float']});
          return true;
        })()
        """
        _ = try await web.evaluateJavaScript(ready, in: nil, contentWorld: Web.world)
        return web
    }

    func testReleasingTheSubscriptionAfterSuccessKeepsTheVideoIsolated() async throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = browser.newTab()
        let web = try await readyVideo(in: tab)
        let handoff = VideoHandoff(in: browser, from: tab, quietly: false, otherwise: nil, spaceRequest: nil)
        let request = VideoLift(handoff: handoff, quietly: false)
        let picture = WKSnapshotConfiguration()
        picture.afterScreenUpdates = false
        let shown = expectation(description: "Accepted by the floating window")
        browser.pageReads.observe(request.capture(picture)) { result in
            result.handleEvents(receiveCancel: { request.cancel() }).sink { value in
                XCTAssertNotNil(value.source)
                handoff.finish()
                shown.fulfill()
            }
        }
        await fulfillment(of: [shown], timeout: 5)
        XCTAssertEqual(browser.pageReads.count, 0)
        let state = "document.documentElement.classList.contains('office-floating') && !window.__officeFloatLanding"
        let floating = try await web.evaluateJavaScript(state, in: nil, contentWorld: Web.world)
        XCTAssertEqual(floating as? Bool, true)
    }

    func testOnlyTheRequestThatIsolatedTheVideoMayPutItBack() async throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = browser.newTab()
        let web = try await readyVideo(in: tab)
        func lift() async throws -> VideoLift {
            let handoff = VideoHandoff(in: browser, from: tab, quietly: false, otherwise: nil, spaceRequest: nil)
            let request = VideoLift(handoff: handoff, quietly: false)
            let picture = WKSnapshotConfiguration()
            picture.afterScreenUpdates = false
            let result = await firstValue(request.capture(picture))
            XCTAssertNotNil(result?.source)
            return request
        }
        let first = try await lift()
        let second = try await lift()
        let landing = "!!window.__officeFloatLanding"
        first.cancel()
        let early = try await web.evaluateJavaScript(landing, in: nil, contentWorld: Web.world)
        XCTAssertEqual(early as? Bool, false)
        second.cancel()
        let restored = try await web.evaluateJavaScript(landing, in: nil, contentWorld: Web.world)
        XCTAssertEqual(restored as? Bool, true)
    }

    /// WebKit processes an isolation command even after its subscriber
    /// is gone. Moving the tab can close its old window at either point.
    func testMovingTheTabNeverLeavesAnIsolatedPage() async throws {
        try await moveVideo(closing: false)
        try await moveVideo(closing: true)
    }

    private func moveVideo(closing: Bool) async throws {
        let original = testWindows.makeWindow(record: WindowRecord())
        let destination = testWindows.makeWindow(record: WindowRecord())
        defer { original.closeAll(); destination.closeAll() }
        let tab = original.newTab()
        tab.setAddressOptimistically(try XCTUnwrap(URL(string: "https://player.example/")))
        let web = try await readyVideo(in: tab)
        original.prefs.floatStyle = .search
        original.lift(tab, quietly: false)
        XCTAssertEqual(original.pageReads.count, 1)
        tab.delegate = destination
        defer { tab.delegate = original }
        if closing { original.pageReads.cancelAll() }
        let limit = Date().addingTimeInterval(4)
        let read = "[!!window.isolatedOnce, document.documentElement.classList.contains('office-floating')]"
        var state: [Bool]?
        repeat {
            state = try await web.evaluateJavaScript(read, in: nil, contentWorld: Web.world) as? [Bool]
            if state == [true, false] && original.pageReads.count == 0 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        } while Date() < limit
        XCTAssertEqual(state, [true, false], "closed old window: \(closing)")
        XCTAssertEqual(original.pageReads.count, 0)
        XCTAssertNil(original.floating)
        XCTAssertNil(destination.floating)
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
