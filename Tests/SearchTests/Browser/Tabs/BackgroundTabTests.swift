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

    override func setUp() { _ = NSApplication.shared }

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

    func testTheFirstBeatAndSubsequentBeatsAreIndependentBetweenApplications() throws {
        let app = isolatedWindows()
        let window = app.makeWindow(record: WindowRecord())
        defer { window.closeAll() }
        let tab = Tab(services: window.pageServices, space: window.spaceID)
        window.prepare(tab)
        window.insert(tab, at: window.tabs.count)
        var time = 100.0
        var pending = [(TimeInterval, @MainActor () -> Void)]()
        func clock() -> TabPace {
            TabPace(now: { time }, schedule: { pending.append(($0, $1)) })
        }
        let first = clock()
        let second = clock()
        var draws = 0
        let token = tab.objectWillChange.sink { draws += 1 }
        defer { token.cancel() }
        first.changing(tab)
        first.changing(tab)
        XCTAssertEqual(draws, 0)
        XCTAssertEqual(pending.count, 1)
        let beat = try XCTUnwrap(pending.first)
        pending.removeAll()
        XCTAssertEqual(beat.0, TabPace.together, accuracy: 0.0001)
        beat.1()
        XCTAssertEqual(draws, 1)
        time += 0.1
        first.changing(tab)
        second.changing(tab)
        XCTAssertEqual(pending.count, 2)
        XCTAssertEqual(try XCTUnwrap(pending.first).0, TabPace.every - 0.1, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(pending.last).0, TabPace.together, accuracy: 0.0001)
    }
}
