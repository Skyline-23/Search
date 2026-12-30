import TabPolicy
import XCTest

final class ColumnRowHandoffTests: XCTestCase {
    func testMissingAndNonLooseSelectionsPreservePosition() {
        let anchors: [(Int?, Int?)] = [(nil, nil), (1, nil), (nil, 2), (-1, 1), (3, 1), (1, 4)]
        for (from, to) in anchors {
            let row = ColumnRowHandoff(leaving: 3, arriving: 4, from: from, to: to)
            XCTAssertEqual((0..<4).map { row.source(for: $0) }, [0, 1, 2, nil])
            XCTAssertNil(row.source(for: -1))
            XCTAssertNil(row.source(for: 4))
        }
        XCTAssertNil(ColumnRowHandoff(leaving: 0, arriving: 5, from: nil, to: 1).source(for: 0))
        XCTAssertNil(ColumnRowHandoff(leaving: 5, arriving: 0, from: 1, to: nil).source(for: 0))
    }

    func testEverySharedNeighbourMapsOnceAndIsRecoveredOnReturn() {
        for leaving in 1...12 {
            for arriving in 1...12 {
                for from in 0..<leaving {
                    for to in 0..<arriving {
                        let there = ColumnRowHandoff(leaving: leaving, arriving: arriving, from: from, to: to)
                        let back = ColumnRowHandoff(leaving: arriving, arriving: leaving, from: to, to: from)
                        var sent = Set<Int>()
                        for index in 0..<arriving {
                            let neighbour = from + index - to
                            let source = there.source(for: index)
                            if (0..<leaving).contains(neighbour) {
                                XCTAssertEqual(source, neighbour)
                            }
                            if let source {
                                XCTAssertTrue(sent.insert(source).inserted)
                                XCTAssertEqual(back.source(for: source), index)
                            }
                        }
                        XCTAssertEqual(sent.count, min(leaving, arriving))
                    }
                }
            }
        }
    }

    func testTheLastSlotCanMoveToTheFrontWithoutOverflow() {
        let row = ColumnRowHandoff(leaving: .max, arriving: .max, from: .max - 1, to: 0)
        XCTAssertEqual(row.source(for: 0), Int.max - 1)
        XCTAssertEqual(row.source(for: 1), 0)
        XCTAssertEqual(row.source(for: .max - 1), Int.max - 2)
    }
}
