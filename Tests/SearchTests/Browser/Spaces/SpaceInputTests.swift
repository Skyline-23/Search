import AppKit
import XCTest
@testable import Search

@MainActor
final class SpaceInputTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() { _ = NSApplication.shared }

    func testOnlyTheOwningApplicationCanTakeTheGesture() throws {
        var installs = 0
        var receive: SpaceInput.Handler?
        let input = SpaceInput { handler in
            installs += 1
            receive = handler
            return {}
        }
        var app = AppDependencies.live
        app.launch = .init { _ in }
        let left = Browsers(pins: .isolated, spaceInput: input) { app }
        let right = isolatedWindows()
        let a = left.makeWindow(record: WindowRecord())
        let b = right.makeWindow(record: WindowRecord())
        let tucked = left.makeWindow(record: WindowRecord())
        defer { a.closeAll(); b.closeAll(); tucked.closeAll() }
        tucked.tucked = true
        left.swipes.start(for: b)
        XCTAssertNil(left.swipes.browser)
        XCTAssertEqual(installs, 0)
        left.swipes.start(for: a)
        left.swipes.start(for: tucked)
        right.swipes.start(for: b)
        left.swipes.glidesHidden = true
        XCTAssertTrue(left.swipes.browser === a)
        XCTAssertTrue(right.swipes.browser === b)
        XCTAssertFalse(right.swipes.glidesHidden)
        XCTAssertEqual(installs, 1)
        let key = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
            windowNumber: 0, context: nil, characters: "1", charactersIgnoringModifiers: "1",
            isARepeat: false, keyCode: 18
        ))
        XCTAssertEqual(receive?(key), false, "A space shortcut must still reach the window")
    }
}
