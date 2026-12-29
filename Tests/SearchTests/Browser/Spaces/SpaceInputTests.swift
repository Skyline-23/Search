import AppKit
import Combine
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
        let events = PassthroughSubject<WindowInput.Event, Never>()
        let input = WindowInput.events(events.handleEvents(receiveSubscription: { _ in
            installs += 1
        }).eraseToAnyPublisher())
        var app = AppDependencies.live
        app.launch = .init { _ in }
        let left = Browsers(pins: .isolated, input: input) { app }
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
        let event = WindowInput.Event(key)
        events.send(event)
        XCTAssertFalse(event.consumed, "A space shortcut must still reach the window")
    }

    func testAppKitCanReadTheDecisionBeforeSendReturnsAndCancellationStopsDelivery() throws {
        let events = PassthroughSubject<WindowInput.Event, Never>()
        let input = WindowInput.events(events.eraseToAnyPublisher())
        var received = 0
        let token = input.publisher(matching: .keyDown).sink { event in
            received += 1
            event.consume()
        }
        let key = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40
        ))
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let accepted = WindowInput.Event(key)
        let ignored = WindowInput.Event(click)
        events.send(accepted)
        events.send(ignored)
        XCTAssertTrue(accepted.consumed)
        XCTAssertFalse(ignored.consumed)
        token.cancel()
        let after = WindowInput.Event(key)
        events.send(after)
        XCTAssertFalse(after.consumed)
        XCTAssertEqual(received, 1)
    }
}
