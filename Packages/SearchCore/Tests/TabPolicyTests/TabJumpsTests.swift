import XCTest
@testable import TabPolicy

/// Previous and Next Visited Tab: each press goes one tab further along the
/// trail, rather than back and forth between two as a quick ⌃Tab does.
final class TabJumpsTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    private func trail(_ ids: UUID...) -> TabJumps {
        var jumps = TabJumps()
        ids.forEach { jumps.visit($0) }
        return jumps
    }

    private func step(_ jumps: inout TabJumps, back: Bool, usable: (UUID) -> Bool = { _ in true }) -> UUID? {
        jumps.step(back: back, usable: usable)
    }

    func testBackGoesFurtherEachPressAndForwardComesAgain() {
        var jumps = trail(a, b, c, d)
        XCTAssertEqual(step(&jumps, back: true), c)
        XCTAssertEqual(step(&jumps, back: true), b)
        XCTAssertEqual(step(&jumps, back: true), a)
        XCTAssertNil(step(&jumps, back: true), "at the start: nowhere further")
        XCTAssertEqual(step(&jumps, back: false), b)
        XCTAssertEqual(step(&jumps, back: false), c)
        XCTAssertEqual(step(&jumps, back: false), d)
        XCTAssertNil(step(&jumps, back: false))
    }

    func testATabIsInTheTrailOnceWhereYouLastWereOnIt() {
        // A, B, A, B: back from B is A, and then nothing, not B again.
        var jumps = trail(a, b, a, b)
        XCTAssertEqual(jumps.trail, [a, b])
        XCTAssertEqual(step(&jumps, back: true), a)
        XCTAssertNil(step(&jumps, back: true))
    }

    func testGoingElsewhereAfterWalkingBackDropsTheStepsAhead() {
        var jumps = trail(a, b, c)
        _ = step(&jumps, back: true)
        _ = step(&jumps, back: true)
        jumps.visit(d)
        XCTAssertEqual(jumps.trail, [a, d])
        XCTAssertNil(step(&jumps, back: false))
        XCTAssertEqual(step(&jumps, back: true), a)
    }

    func testTabsOutOfReachArePassedOverButKept() {
        var jumps = trail(a, b, c, d)
        // B and C closed or in another space.
        XCTAssertEqual(step(&jumps, back: true, usable: { $0 != self.b && $0 != self.c }), a)
        XCTAssertEqual(jumps.trail, [a, b, c, d])
        XCTAssertEqual(step(&jumps, back: false, usable: { $0 != self.b }), c, "its space back: there again")
    }

    func testNothingToGoToLeavesTheTrailWhereItWas() {
        var jumps = trail(a, b)
        XCTAssertNil(step(&jumps, back: true, usable: { _ in false }))
        XCTAssertEqual(jumps.index, 1)
        XCTAssertEqual(step(&jumps, back: true), a)
    }

    func testTheTrailIsKeptShort() {
        var jumps = TabJumps()
        for _ in 0..<(TabJumps.limit + 20) { jumps.visit(UUID()) }
        XCTAssertEqual(jumps.trail.count, TabJumps.limit)
        XCTAssertEqual(jumps.index, TabJumps.limit - 1)
    }
}
