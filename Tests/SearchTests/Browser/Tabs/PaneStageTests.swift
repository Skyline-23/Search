import AppKit
import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class PaneStageTests: WindowTestCase {
    func testReusingAWindowOnlyDeliversEventsToTheNewOwner() throws {
        let one = PanePresentation()
        let two = PanePresentation()
        let frame = CGRect(x: -20_000, y: -20_000, width: 900, height: 500)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let stage = PaneStage(frame: CGRect(origin: .zero, size: frame.size))
        stage.presentation = one
        window.contentView = stage
        defer { window.close() }
        XCTAssertTrue(one.stage(in: window) === stage)
        XCTAssertNil(two.stage(in: window))
        stage.presentation = two
        XCTAssertNil(one.stage(in: window))
        XCTAssertTrue(two.stage(in: window) === stage)

        var first = 0, second = 0
        let a = one.events.sink { if case .action(.swap) = $0 { first += 1 } }
        let b = two.events.sink { if case .action(.swap) = $0 { second += 1 } }
        defer { a.cancel(); b.cancel() }
        stage.act(.swap)
        XCTAssertEqual(first, 0)
        XCTAssertEqual(second, 1)
        window.contentView = nil
        XCTAssertNil(two.stage(in: window))
        stage.act(.swap)
        XCTAssertEqual(second, 1)
    }

    func testAReleasedSlotReceivesTheRequestedPageOnTheNextLayout() throws {
        let tab = Tab(services: testWindows.pageServices, bench: true)
        tab.setAddressOptimistically(try XCTUnwrap(URL(string: "https://page.invalid")))
        let frame = CGRect(x: -20_000, y: -20_000, width: 900, height: 500)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let stage = PaneStage(frame: CGRect(origin: .zero, size: frame.size))
        window.contentView = stage
        defer {
            tab.close()
            window.close()
        }
        stage.show([tab], split: nil, focused: tab.id)
        stage.layoutSubtreeIfNeeded()
        let web = try XCTUnwrap(tab.built)
        let slot = try XCTUnwrap(web.superview as? StageView)
        XCTAssertTrue(web.window === window)

        // A page can be released between layouts. Re-use the same view
        // to exercise an identical address without depending on malloc
        // returning the previous web view's address for the next one.
        slot.show(nil)
        XCTAssertNil(web.window)
        stage.show([tab], split: nil, focused: tab.id)
        stage.layoutSubtreeIfNeeded()
        XCTAssertTrue(web.superview === slot)
        XCTAssertTrue(web.window === window)
    }
}
