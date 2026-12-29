import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class SpaceSlideTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testASecondRegistryCannotMoveOrFinishTheFirstSlide() {
        _ = NSApplication.shared
        let one = isolatedWindows(), two = isolatedWindows()
        let left = one.makeWindow(record: WindowRecord())
        let right = two.makeWindow(record: WindowRecord())
        let windows = [left, right].map { browser in
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 400),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSView()
            browser.window = window
            return window
        }
        let first = one.swipes.slides, second = two.swipes.slides
        defer {
            first.pause()
            second.pause()
            left.closeAll()
            right.closeAll()
            for window in windows { window.close() }
        }

        // The display links cannot tick between these synchronous calls.
        var landings = [String]()
        let a = SwipeGlide(left, to: 120), b = SwipeGlide(right, to: 180)
        first.play(a, observing: a.phases.sink { if $0 == .finished { landings.append("left") } })
        second.play(b, observing: b.phases.sink { if $0 == .finished { landings.append("right") } })
        XCTAssertTrue(landings.isEmpty)
        XCTAssertFalse(first.idle)
        XCTAssertFalse(second.idle)
        first.rebase(by: 20)
        second.stop()
        XCTAssertEqual(landings, ["right"])
        XCTAssertEqual(right.spaceSwipe, 180)
        XCTAssertFalse(first.idle)
        first.stop()
        XCTAssertEqual(left.spaceSwipe, 140)
        XCTAssertEqual(landings, ["right", "left"])
        XCTAssertEqual(first.started, 1)
        XCTAssertEqual(second.started, 1)

        let cancelled = SwipeGlide(left, to: 220)
        first.play(cancelled, observing: cancelled.phases.sink { _ in landings.append("cancelled") })
        first.pause()
        first.stop()
        XCTAssertTrue(first.idle)
        XCTAssertEqual(left.spaceSwipe, 140)
        XCTAssertEqual(landings, ["right", "left"])
    }

    func testAnUnhostedSlidePublishesLandingBeforeCompletion() {
        _ = NSApplication.shared
        let app = isolatedWindows()
        let browser = app.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let slide = SwipeGlide(browser, to: 70, landing: 0)
        var phases = [SwipeGlide.Phase]()
        var completed = false
        app.swipes.slides.play(slide, observing: slide.phases.sink(receiveCompletion: { _ in
            completed = true
        }, receiveValue: { phases.append($0) }))
        XCTAssertEqual(phases, [.halfway, .landing, .finished])
        XCTAssertTrue(completed)
        XCTAssertTrue(app.swipes.slides.idle)
        XCTAssertEqual(browser.spaceSwipe, 0)
    }
}
