import Foundation
import TabPolicy
import XCTest

final class PageLimitTests: XCTestCase {
    private let now = Date()

    /// A page of a hundred bytes unless said, used `minutes` ago.
    private func open(_ pid: pid_t, _ minutes: Double, bytes: UInt64 = 100, kept: Bool = false) -> PageLimit.Page {
        PageLimit.Page(pid: pid, bytes: bytes, touched: now.addingTimeInterval(-minutes * 60), kept: kept)
    }

    func testTheOneUsedLongestAgoGoesFirst() {
        let pages = [open(1, 20), open(2, 90), open(3, 40)]
        XCTAssertEqual(PageLimit.next(pages, over: 250, now: now), 2)
        XCTAssertEqual(PageLimit.next(pages, over: 250, tried: [2], now: now), 3, "one that wouldn't sleep is passed over")
        XCTAssertNil(PageLimit.next(pages, over: 250, tried: [1, 2, 3], now: now), "each is tried once a pass, so a pass ends")
    }

    func testNothingGoesOnceUnderTheLimit() {
        let pages = [open(1, 20), open(2, 90)]
        XCTAssertNil(PageLimit.next(pages, over: 200, now: now), "at the limit isn't past it")
        XCTAssertEqual(PageLimit.next(pages, over: 199, now: now), 2)
        XCTAssertNil(PageLimit.next([], over: 0, now: now))
    }

    func testAProcessCountsOnceHoweverManyPagesShareIt() {
        let pages = [open(1, 20), open(1, 30), open(1, 40), open(2, 10)]
        XCTAssertNil(PageLimit.next(pages, over: 200, now: now), "two processes of a hundred, not four pages of a hundred")
    }

    func testAPageUsedInTheLastFiveMinutesStays() {
        XCTAssertNil(PageLimit.next([open(1, 4.9)], over: 0, now: now))
        XCTAssertEqual(PageLimit.next([open(1, 5)], over: 0, now: now), 1)
    }

    func testAKeptPageStaysAndDoesNotStopTheRest() {
        let pages = [open(1, 90, bytes: 1000, kept: true), open(2, 20)]
        XCTAssertEqual(PageLimit.next(pages, over: 500, now: now), 2)
        XCTAssertNil(PageLimit.next([pages[0]], over: 500, now: now), "over the limit, with nothing left that may sleep")
    }

    /// Nothing comes back from a process until its last page has gone.
    func testASharedProcessGoesWholeOrNotAtAll() {
        XCTAssertEqual(PageLimit.next([open(1, 90), open(1, 60, kept: true), open(2, 20)], over: 100, now: now), 2,
                       "a page that stays keeps its process: putting the other to sleep would free nothing")
        XCTAssertEqual(PageLimit.next([open(1, 90), open(1, 2), open(2, 20)], over: 100, now: now), 2,
                       "so does one used just now")
        XCTAssertEqual(PageLimit.next([open(1, 90), open(1, 10), open(2, 20)], over: 100, now: now), 2,
                       "a process was last used when its last page was")
    }

    func testTheShareOfThisMacsMemory() {
        XCTAssertNil(PageLimit.off.bytes(of: 16_000))
        XCTAssertEqual(PageLimit.quarter.bytes(of: 16_000), 4_000)
        XCTAssertEqual(PageLimit.half.bytes(of: 16_000), 8_000)
    }

    func testAProcessTieIsIndependentOfPageOrder() {
        let pages = [open(8, 90), open(4, 90), open(5, 80)]
        XCTAssertEqual(PageLimit.next(pages, over: 299, now: now), 4)
        XCTAssertEqual(PageLimit.next(pages.reversed(), over: 299, now: now), 4)
        XCTAssertEqual(PageLimit.next(pages, over: 299, tried: [4], now: now), 8)
    }

    func testLargeReportedSizesCannotWrapTheTotal() {
        let pages = [open(8, 90, bytes: .max), open(4, 60, bytes: 1)]
        XCTAssertEqual(PageLimit.next(pages, over: .max, now: now), 8)
    }

    func testTheCheapBudgetCheckAgreesAtTheBoundaryAndPastUInt64Max() {
        XCTAssertFalse(PageLimit.exceeds([], limit: 0))
        XCTAssertFalse(PageLimit.exceeds([50, 50], limit: 100))
        XCTAssertTrue(PageLimit.exceeds([51, 50], limit: 100))
        XCTAssertTrue(PageLimit.exceeds([.max, 1], limit: .max))
    }
}
