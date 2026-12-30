import AppKit
import XCTest
@testable import Search

@MainActor
final class TabClosingTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testPreviewIgnoresCloseAndTheSplitTitleStillClosesItsLeadingTab() throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let leading = try XCTUnwrap(browser.active)
        let focused = browser.open(try XCTUnwrap(URL(string: "about:blank#focused")), foreground: true)

        TabClosing.inactive.perform(on: focused, in: browser)
        XCTAssertEqual(browser.tabs.map(\.id), [leading.id, focused.id])
        TabClosing.leading(leading).perform(on: focused, in: browser)
        XCTAssertEqual(browser.tabs.map(\.id), [focused.id])
        XCTAssertTrue(browser.active === focused)
    }

    func testConsecutiveClosesKeepTheFirstWidthOnlyInTheOriginatingStrip() async throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let survivor = try XCTUnwrap(browser.active)
        let strip = StripWidthHold(), sibling = StripWidthHold()
        let url = try XCTUnwrap(URL(string: "about:blank#closing"))
        let first = browser.open(url, foreground: true)
        let next = browser.open(url, foreground: true)

        TabClosing.strip(strip, 120).perform(on: first, in: browser)
        TabClosing.strip(strip, 175).perform(on: next, in: browser)
        XCTAssertEqual(strip.width, 120)
        XCTAssertNil(sibling.width)
        XCTAssertEqual(browser.tabs.map(\.id), [survivor.id])
        for _ in 0..<200 where strip.width != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(strip.width)
    }

    func testDelayedReleaseDoesNotKeepADiscardedStripAlive() {
        weak var discarded: StripWidthHold?
        do {
            let strip = StripWidthHold()
            discarded = strip
            strip.hold(200, motion: Motion(system: Motion.Fixed(reduceMotion: true, conservePower: false)))
        }
        XCTAssertNil(discarded)
    }
}
