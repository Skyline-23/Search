import AppKit
import WebKit
import XCTest
@testable import Search

@MainActor
final class WheelGlideTests: WindowTestCase {
    private func wheel(precise: Bool = false) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                          wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -1)
        let wheel = try XCTUnwrap(NSEvent(cgEvent: event))
        XCTAssertEqual(wheel.hasPreciseScrollingDeltas, precise)
        return wheel
    }

    func testWheelOptInStaysWithItsPageAndPreciseInputTakesOver() throws {
        _ = NSApplication.shared
        let a = testWindows.pageServices
        let b = isolatedWindows().pageServices
        a.prefs.wheelGlides = true
        b.prefs.wheelGlides = false
        let page = PageView(surface: a.surface, frame: .zero, configuration: a.configuration())
        let other = PageView(surface: b.surface, frame: .zero, configuration: b.configuration())
        let precise = try wheel(precise: true)
        page.scrollWheel(with: precise)
        XCTAssertNil(page.glider)
        other.scrollWheel(with: try wheel())
        XCTAssertNil(other.glider)
        page.scrollWheel(with: try wheel())
        let glide = try XCTUnwrap(page.glider)
        XCTAssertTrue(glide.active)
        page.scrollWheel(with: precise)
        XCTAssertFalse(glide.active, "the trackpad takes over immediately (#2821)")
        page.scrollWheel(with: try wheel())
        XCTAssertTrue(glide.active)
        page.attach(to: b.surface)
        XCTAssertTrue(page.surface === other.surface)
        XCTAssertFalse(a.views.contains(page))
        XCTAssertTrue(b.views.contains(page))
        XCTAssertTrue(page.surface.midi === b.midi)
        XCTAssertTrue(page.surface.menus.prefs === b.prefs)
        XCTAssertFalse(glide.active)
        page.scrollWheel(with: try wheel())
        XCTAssertFalse(glide.active)
        XCTAssertTrue(a.prefs.wheelGlides)
        XCTAssertFalse(b.prefs.wheelGlides)
    }

    func testReduceMotionLeavesTheNotchAlone() throws {
        _ = NSApplication.shared
        let motion = testWindows.pageServices.prefs.motion
        motion.testReduceMotion = true
        let view = NSView()
        let glide = WheelGlide(view)
        XCTAssertFalse(glide.take(try wheel(), motion: motion))
        XCTAssertFalse(glide.active)
    }
}
