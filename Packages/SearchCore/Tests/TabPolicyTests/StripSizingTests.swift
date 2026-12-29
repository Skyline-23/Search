import TabPolicy
import XCTest

final class StripSizingTests: XCTestCase {
    private let bounds: ClosedRange<CGFloat> = 36...186

    func testPinsAndEmptyGroupsDoNotClaimAnExtraTab() {
        let row = StripSizing(fixed: 103, flexibleCount: 0, splits: [])
        XCTAssertEqual(row.fit(in: 0, within: bounds), 186)
        XCTAssertEqual(row.content(at: 186), 103)
    }

    func testTightAndWideRowsCanOverflowOrLeaveUnusedSpace() {
        let row = StripSizing(fixed: 47, flexibleCount: 3, splits: [])
        XCTAssertEqual(row.fit(in: 120, within: bounds), 36)
        XCTAssertEqual(row.content(at: 36), 155)
        XCTAssertEqual(row.fit(in: 213.5, within: bounds), 55.5)
        XCTAssertEqual(row.content(at: 55.5), 213.5)
        XCTAssertEqual(row.fit(in: 900, within: bounds), 186)
        XCTAssertEqual(row.content(at: 186), 605)
    }

    func testSplitPagesShareOneSlotAndHaveTheirOwnLimits() {
        let row = StripSizing(fixed: 30, flexibleCount: 3, splits: [2, 3])
        XCTAssertEqual(row.fit(in: 30 + 136 + 196 + 36, within: bounds), 36)
        XCTAssertEqual(row.content(at: 36), 30 + 136 + 196 + 36)
        XCTAssertEqual(row.content(at: 100), 30 + 155 + 220 + 100, accuracy: 0.001)
        XCTAssertEqual(row.content(at: 186), 30 + 210 + 300 + 186)
    }

    func testFittingAndContentUseTheSameSlotsAcrossWindowResizes() {
        for count in [1, 2, 8, 118, 418] {
            for splits in [[], [2], [3, 4], [2, 2, 3, 4]] where splits.count <= count {
                let row = StripSizing(fixed: 51, flexibleCount: count, splits: splits)
                var previous: CGFloat = 0
                for room in stride(from: CGFloat(0), to: 4000, by: 17) {
                    let width = row.fit(in: room, within: bounds)
                    XCTAssertTrue(bounds.contains(width))
                    XCTAssertGreaterThanOrEqual(width, previous)
                    let expected = splits.reduce(CGFloat(51)) { sum, pages in
                        sum + StripSizing.splitWidth(base: width, pages: pages)
                    } + CGFloat(count - splits.count) * width
                    XCTAssertEqual(row.content(at: width), expected, accuracy: 0.001)
                    previous = width
                }
            }
        }
    }
}
