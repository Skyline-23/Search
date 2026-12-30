import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class AudioWatchTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testQueuedSoundCannotReachTheReplacementPage() async throws {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let first = WKWebView(frame: .zero, configuration: config)
        let second = WKWebView(frame: .zero, configuration: config)
        guard first.responds(to: NSSelectorFromString("_isPlayingAudio")) else {
            throw XCTSkip("This WebKit does not expose page audio")
        }
        var heard: [Bool] = []
        func listen(_ web: WKWebView) throws -> PageObservation<AudioWatch> {
            let watch = try XCTUnwrap(AudioWatch(web))
            let updates = watch.changes.sink { heard.append($0) }
            return PageObservation(watch: watch, updates: updates)
        }

        var active = try listen(first)
        weak var retired: AudioWatch?
        retired = active.watch
        XCTAssertNotNil(retired)
        active.watch.observeValue(forKeyPath: "_isPlayingAudio", of: first, change: [.newKey: true], context: nil)
        active = try listen(second)
        XCTAssertNil(retired)
        active.watch.observeValue(forKeyPath: "_isPlayingAudio", of: second, change: [.newKey: false], context: nil)
        let turn = expectation(description: "Both queued notifications have run")
        DispatchQueue.main.async { turn.fulfill() }
        await fulfillment(of: [turn], timeout: 3)
        withExtendedLifetime(active) { XCTAssertEqual(heard, [false]) }
    }
}
