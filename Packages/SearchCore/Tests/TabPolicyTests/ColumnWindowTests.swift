import XCTest
import TabPolicy

final class ColumnWindowTests: XCTestCase {
    func testReversingWithinOneRoomReusesTheSameRows() {
        var window = ColumnViewport.drawingWindow(at: 8, previous: nil)
        for top in 9...14 { window = ColumnViewport.drawingWindow(at: top, previous: window) }
        XCTAssertEqual(window, 7..<22)
        for top in (8...14).reversed() {
            XCTAssertEqual(ColumnViewport.drawingWindow(at: top, previous: window), window)
        }
    }

    func testContinuingPastOneRoomReleasesTheFarEdge() {
        XCTAssertEqual(ColumnViewport.drawingWindow(at: 15, previous: 7..<22), 8..<23)
        XCTAssertEqual(ColumnViewport.drawingWindow(at: 7, previous: 7..<22), 6..<21)
        XCTAssertEqual(ColumnViewport.drawingWindow(at: -1, previous: -1..<8), -2..<8)
    }

    func testJumpingDrawsOnlyTheDestinationAndItsNeighbours() {
        XCTAssertEqual(ColumnViewport.drawingWindow(at: 90, previous: -1..<14), 89..<98)
        XCTAssertEqual(ColumnViewport.drawingWindow(at: 0, previous: 79..<94), -1..<8)
        XCTAssertEqual(ColumnViewport.drawingWindow(at: 12, previous: nil), 11..<20)
    }

    func testTheWholeViewportAndOneStepEitherSideStayInTheWindow() {
        var previous: Range<Int>?
        for top in Array(-2...120) + Array((0...120).reversed()) + [30, 31, 30, 70, 3, 2] {
            let window = ColumnViewport.drawingWindow(at: top, previous: previous)
            XCTAssertTrue(window.contains(top - 1))
            XCTAssertTrue(window.contains(top + 7))
            XCTAssertLessThanOrEqual(window.count, 15)
            previous = window
        }
    }

    func testAQuickReversalKeepsOverlappingRowsButAnInitialJumpDoesNot() {
        let first = ColumnViewport.scrolling(offset: 0, height: 600, total: 1280, previous: nil)
        XCTAssertEqual(first, 0..<8)
        let last = ColumnViewport.scrolling(offset: 680, height: 600, total: 1280, previous: first)
        XCTAssertEqual(last, 5..<13)
        let returning = ColumnViewport.scrolling(offset: 300, height: 600, total: 1280, previous: last)
        XCTAssertEqual(returning, 2..<13)
        XCTAssertEqual(ColumnViewport.scrolling(offset: 680, height: 600, total: 1280, previous: returning), returning)
    }

    func testRapidChangesStayInsideTheContentAndKeepTheReversalBudget() {
        for end in [4, 8, 12, 15, 19, 140] {
            let bounds = 0..<end
            for from in 0..<end {
                let previous = ColumnViewport.drawingWindow(at: from, previous: nil, within: bounds)
                for to in -3...end {
                    let next = ColumnViewport.drawingWindow(at: to, previous: previous, within: bounds)
                    let needed = ColumnViewport.drawingWindow(at: to, previous: nil, within: bounds)
                    XCTAssertEqual(next.clamped(to: bounds), next)
                    XCTAssertEqual(needed.clamped(to: next), needed)
                    XCTAssertLessThanOrEqual(next.count, 15)
                }
            }
        }
    }

    func testUnmeasuredOrTransientGeometryKeepsAValidWindow() {
        XCTAssertEqual(ColumnViewport.scrolling(offset: .nan, height: .infinity, total: 0, previous: nil), -1..<8)
        XCTAssertEqual(ColumnViewport.scrolling(offset: -.infinity, height: 600, total: 1200, previous: nil), 0..<8)
    }

    func testEveryCentredArrivalCoversTheRoomWithoutDrawingTwoScreens() {
        for room: CGFloat in [340, 610, 720, 914.5] {
            let total: CGFloat = 5230
            for y in stride(from: CGFloat.zero, through: total - 30, by: 13) {
                let rect = CGRect(x: 0, y: y, width: 1, height: 30)
                let top = min(total - room, max(0, rect.midY - room / 2))
                let (lo, hi) = ColumnViewport.destination(for: rect, room: room, total: total, scrolling: nil)
                XCTAssertLessThanOrEqual(lo, top)
                XCTAssertGreaterThanOrEqual(hi, top + room)
                XCTAssertGreaterThanOrEqual(lo, 0)
                XCTAssertLessThanOrEqual(hi, total)
                XCTAssertLessThanOrEqual(hi - lo, room * 1.5 + 0.01)
            }
        }
    }

    func testSameSpaceSelectionCoversBothMinimumScrollDirections() {
        let current: (CGFloat, CGFloat) = (1200, 2100)
        let up = CGRect(x: 0, y: 540, width: 1, height: 30)
        let down = up.offsetBy(dx: 0, dy: 2790)
        let above = ColumnViewport.destination(for: up, room: 600, total: 5000, scrolling: current)
        XCTAssertLessThanOrEqual(above.0, up.minY)
        XCTAssertGreaterThanOrEqual(above.1, up.minY + 600)
        let below = ColumnViewport.destination(for: down, room: 600, total: 5000, scrolling: current)
        XCTAssertLessThanOrEqual(below.0, down.maxY - 600)
        XCTAssertGreaterThanOrEqual(below.1, down.maxY)
    }
}
