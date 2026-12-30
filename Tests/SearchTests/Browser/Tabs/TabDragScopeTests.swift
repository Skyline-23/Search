import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class TabDragScopeTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testASecondRegistryCanCarryIndependently() {
        _ = NSApplication.shared
        let left = isolatedWindows(), right = isolatedWindows()
        let first = left.tabDrag, second = right.tabDrag
        XCTAssertTrue(first === left.tabDrag)
        XCTAssertFalse(first.pairHint === second.pairHint)
        XCTAssertFalse(first.merge === second.merge)
        XCTAssertFalse(first.lift === second.lift)
        XCTAssertFalse(first.scroll === second.scroll)

        var ended = [String]()
        let a = first.carries.interruptions().sink { _ in ended.append("first") }
        let b = second.carries.interruptions().sink { _ in ended.append("second") }
        first.carries.endAll()
        XCTAssertEqual(ended, ["first"])
        XCTAssertEqual(second.carries.count, 1)
        a.cancel()
        b.cancel()
        b.cancel()
        XCTAssertEqual(second.carries.count, 0)
        second.carries.endAll()
        XCTAssertEqual(ended, ["first"])
    }

    func testCarriesSubscribeOnlyToTheInjectedSourceAndStopOnRelease() throws {
        _ = NSApplication.shared
        var installs = 0, stops = 0
        let events = PassthroughSubject<WindowInput.Event, Never>()
        let input = WindowInput.events(events.handleEvents(receiveSubscription: { _ in installs += 1 },
                                                           receiveCancel: { stops += 1 }).eraseToAnyPublisher())
        let drag = TabDrag(input: input)
        let other = TabDrag(input: nil)
        var ended = 0
        let first = drag.carries.interruptions().sink { _ in ended += 1 }
        let second = drag.carries.interruptions().sink { _ in ended += 1 }
        let unrelated = other.carries.interruptions().sink { _ in XCTFail("An unrelated carry ended") }
        defer { second.cancel(); unrelated.cancel() }
        XCTAssertEqual(installs, 1)
        first.cancel()
        XCTAssertEqual(stops, 0)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let press = WindowInput.Event(event)
        events.send(press)
        XCTAssertFalse(press.consumed)
        XCTAssertEqual(ended, 1)
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(other.carries.count, 1)
        drag.testPointer = .zero
        drag.openedAt = 123
        XCTAssertNil(other.testPointer)
        XCTAssertNil(other.openedAt)
    }

    func testOnlyAnObservedRowRetainsClicksAndItReleasesItsMonitor() throws {
        let events = PassthroughSubject<WindowInput.Event, Never>()
        var installs = 0, stops = 0
        let input = WindowInput.events(events.handleEvents(
            receiveSubscription: { _ in installs += 1 },
            receiveCancel: { stops += 1 }
        ).eraseToAnyPublisher())
        var drag: TabDrag? = TabDrag(input: input)
        let other = TabDrag(input: .events(Empty(completeImmediately: false).eraseToAnyPublisher()))
        XCTAssertEqual(installs, 0)
        XCTAssertEqual(drag?.clicks.count, 1)
        XCTAssertEqual(installs, 1)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [.option],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            eventNumber: 1, clickCount: 2, pressure: 1
        ))
        events.send(WindowInput.Event(event))
        drag?.clicks.claim(event)
        XCTAssertTrue(drag?.clicks.heldByCross == true)
        XCTAssertEqual(drag?.clicks.count, 2)
        XCTAssertEqual(drag?.clicks.flags, [.option])
        XCTAssertFalse(other.clicks.heldByCross)
        XCTAssertEqual(other.clicks.count, 1)
        XCTAssertEqual(other.clicks.flags, [])
        events.send(WindowInput.Event(event))
        XCTAssertFalse(try XCTUnwrap(drag).clicks.heldByCross)
        XCTAssertEqual(installs, 1)
        weak var observation: TabClicks?
        observation = drag?.clicks
        XCTAssertNotNil(observation)
        drag = nil
        XCTAssertNil(observation)
        XCTAssertEqual(stops, 1)
    }
}
