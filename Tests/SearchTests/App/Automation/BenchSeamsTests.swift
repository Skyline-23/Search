import AppKit
import XCTest
@testable import Search

@MainActor
final class BenchSeamsTests: XCTestCase {
    /// Install the probe only on this test's subclass. Never order it in.
    private final class Hidden: NSWindow {
        override func toggleFullScreen(_ sender: Any?) {
            XCTFail("a simulated toggle must never reach AppKit")
        }
        override func deminiaturize(_ sender: Any?) {
            XCTFail("a simulated restore must never order a window in")
        }
    }

    private func window() -> NSWindow {
        _ = NSApplication.shared
        let window = Hidden(contentRect: NSRect(x: 0, y: 0, width: 70, height: 60),
                            styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    func testTwoProbesKeepIndependentStyleVisibilityAndCounters() {
        let first = window(), second = window(), real = window()
        defer {
            for window in [first, second, real] {
                BenchSeams.restore(window)
                window.close()
            }
        }
        let mask = first.styleMask, state = first.occlusionState, minimized = first.isMiniaturized
        let a = BenchSeams.fake(first)
        let b = BenchSeams.fake(second)
        XCTAssertTrue(BenchSeams.fake(first) === a)
        XCTAssertFalse(a === b)
        XCTAssertNil(BenchSeams.current(real))
        a.fullScreen = true
        a.visible = true
        a.minimized = true
        b.fullScreen = false
        b.visible = false
        b.minimized = true
        XCTAssertTrue(first.styleMask.contains(.fullScreen))
        XCTAssertFalse(second.styleMask.contains(.fullScreen))
        XCTAssertTrue(first.occlusionState.contains(.visible))
        XCTAssertFalse(second.occlusionState.contains(.visible))
        XCTAssertTrue(first.isMiniaturized)
        first.deminiaturize(nil)
        XCTAssertFalse(first.isMiniaturized)
        XCTAssertTrue(second.isMiniaturized)
        first.toggleFullScreen(nil)
        XCTAssertEqual(a.toggles, 1)
        XCTAssertEqual(b.toggles, 0)
        XCTAssertFalse(real.styleMask.contains(.fullScreen))
        BenchSeams.restore(first)
        XCTAssertNil(BenchSeams.current(first))
        XCTAssertEqual(first.styleMask, mask)
        XCTAssertEqual(first.occlusionState, state)
        XCTAssertEqual(first.isMiniaturized, minimized)
        XCTAssertTrue(second.isMiniaturized)
        XCTAssertFalse(first.isVisible)
        XCTAssertFalse(second.isVisible)
    }

    func testRestoringTheWindowReleasesTheSimulation() {
        let window = window()
        defer { window.close() }
        weak var released: BenchSeams?
        autoreleasepool {
            let state = BenchSeams.fake(window)
            released = state
            state.minimized = true
            BenchSeams.restore(window)
        }
        XCTAssertNil(released)
        XCTAssertNil(BenchSeams.fake(window).minimized)
        BenchSeams.restore(window)
    }
}
