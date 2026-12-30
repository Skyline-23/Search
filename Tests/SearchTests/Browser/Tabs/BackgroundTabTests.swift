import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class BackgroundTabTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
    }

    func testOnlyTheOwnersBackgroundRowsWaitForTheNextDraw() throws {
        let app = isolatedWindows()
        let window = app.makeWindow(record: WindowRecord())
        let sibling = app.makeWindow(record: WindowRecord())
        let other = isolatedWindows().makeWindow(record: WindowRecord())
        XCTAssertTrue(window.pageServices.pace === sibling.pageServices.pace)
        XCTAssertFalse(window.pageServices.pace === other.pageServices.pace)
        let tab = Tab(services: window.pageServices, space: window.spaceID)
        window.prepare(tab)
        defer { tab.close() }
        XCTAssertFalse(window.keepsBehind(tab))
        let space = UUID()
        window.parked[space] = Parked(tabs: [tab], active: nil)
        XCTAssertTrue(window.keepsBehind(tab))
        XCTAssertFalse(sibling.keepsBehind(tab))
        window.parked[space] = nil
        XCTAssertFalse(window.keepsBehind(tab))
        window.insert(tab, at: window.tabs.count)
        XCTAssertTrue(window.keepsBehind(tab))
        window.activeID = tab.id
        XCTAssertFalse(window.keepsBehind(tab))
        window.closeAll()
        sibling.closeAll()
        other.closeAll()
    }

    @MainActor
    private final class ManualClock: TabPace.Clock {
        var now = 100.0
        var pending = [(TimeInterval, PassthroughSubject<Void, Never>)]()
        func beat(after delay: TimeInterval) -> AnyPublisher<Void, Never> {
            let publisher = PassthroughSubject<Void, Never>()
            pending.append((delay, publisher))
            return publisher.eraseToAnyPublisher()
        }
    }

    func testTheFirstBeatAndSubsequentBeatsAreIndependentBetweenApplications() throws {
        let app = isolatedWindows()
        let window = app.makeWindow(record: WindowRecord())
        defer { window.closeAll() }
        let tab = Tab(services: window.pageServices, space: window.spaceID)
        window.prepare(tab)
        window.insert(tab, at: window.tabs.count)
        let clock = ManualClock()
        let first = TabPace(clock: clock)
        let second = TabPace(clock: clock)
        var draws = 0
        let token = tab.objectWillChange.sink { draws += 1 }
        defer { token.cancel() }
        first.changing(tab)
        first.changing(tab)
        XCTAssertEqual(draws, 0)
        XCTAssertEqual(clock.pending.count, 1)
        let beat = try XCTUnwrap(clock.pending.first)
        clock.pending.removeAll()
        XCTAssertEqual(beat.0, TabPace.together, accuracy: 0.0001)
        beat.1.send()
        XCTAssertEqual(draws, 1)
        clock.now += 0.1
        first.changing(tab)
        second.changing(tab)
        XCTAssertEqual(clock.pending.count, 2)
        XCTAssertEqual(try XCTUnwrap(clock.pending.first).0, TabPace.every - 0.1, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(clock.pending.last).0, TabPace.together, accuracy: 0.0001)
        beat.1.send()
        XCTAssertEqual(draws, 1, "a stale tick must not flush newly queued changes")
        try XCTUnwrap(clock.pending.first).1.send()
        XCTAssertEqual(draws, 2)
        try XCTUnwrap(clock.pending.last).1.send()
        XCTAssertEqual(draws, 3)
    }

    func testDiscardingTheClockOwnerCancelsTheQueuedDraw() throws {
        let app = isolatedWindows()
        let window = app.makeWindow(record: WindowRecord())
        defer { window.closeAll() }
        let tab = Tab(services: window.pageServices, space: window.spaceID)
        window.prepare(tab)
        window.insert(tab, at: window.tabs.count)
        let clock = ManualClock()
        var owner: TabPace? = TabPace(clock: clock)
        weak var reference: TabPace?
        reference = owner
        var draws = 0
        let subscription = tab.objectWillChange.sink { draws += 1 }
        owner?.changing(tab)
        let beat = try XCTUnwrap(clock.pending.first)
        owner = nil
        XCTAssertNil(reference)
        beat.1.send()
        withExtendedLifetime(subscription) { XCTAssertEqual(draws, 0) }
    }
}
