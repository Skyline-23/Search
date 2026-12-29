import Foundation
import XCTest
@testable import WebGeometry

final class WheelSpringTests: XCTestCase {
    func testWheelGlideSpringIsMonotonicConservesDistanceAndClampsFrameDrops() {
        var spring = WheelSpring()
        spring.add(dx: 0, dy: -WheelSpring.line)
        var deltas: [CGFloat] = []
        var settled = false
        for _ in 0..<120 {
            let result = spring.step(dt: 1.0 / 120)
            deltas.append(result.dy)
            if result.settled {
                settled = true
                break
            }
        }
        XCTAssertTrue(settled, "Single notch settles cleanly")
        XCTAssertEqual(deltas.reduce(0, +), -WheelSpring.line, "Exact pixel distance conserved")
        XCTAssertTrue(deltas.allSatisfy { $0 <= 0 }, "No overshoot or reverse step")
        // Smooth ramp-in: first 120 Hz frame does not spike higher than the peak frame.
        let peak = deltas.map { abs($0) }.max() ?? 0
        XCTAssertLessThan(abs(deltas.first ?? 0), peak, "Spring ramps in smoothly instead of spiking on frame 1")

        // A heavy-page main-thread stall (e.g. 150 ms) is clamped to maxFrame so it cannot jump.
        var stalled = WheelSpring()
        stalled.add(dx: 0, dy: -WheelSpring.line * 3)
        let firstJump = stalled.step(dt: 0.15)
        XCTAssertFalse(firstJump.settled)
        XCTAssertLessThan(abs(firstJump.dy), WheelSpring.line, "Frame-drop clamp prevents huge jumps on stalled frames")

        // Chaining notches mid-glide conserves total distance; reversing direction drops leftover momentum.
        var chained = WheelSpring()
        chained.add(dx: 0, dy: -WheelSpring.line)
        for _ in 0..<6 { _ = chained.step(dt: 1.0 / 120) }
        chained.add(dx: 0, dy: -WheelSpring.line)
        var total = chained.y.done
        for _ in 0..<160 {
            let r = chained.step(dt: 1.0 / 120)
            total += r.dy
            if r.settled { break }
        }
        XCTAssertEqual(total, -WheelSpring.line * 2, "Chained notches conserve full distance")

        var reversed = WheelSpring()
        reversed.add(dx: 0, dy: -WheelSpring.line * 2)
        for _ in 0..<4 { _ = reversed.step(dt: 1.0 / 120) }
        let atTurn = reversed.y.moved
        reversed.add(dx: 0, dy: WheelSpring.line)
        XCTAssertEqual(reversed.y.velocity, 0, "Reversing scroll direction resets momentum immediately")
        XCTAssertEqual(reversed.y.target, atTurn + WheelSpring.line, accuracy: 0.001)
    }

    func testTwoAxesShareASettlingFrameAndKeepFractionalInput() {
        for hz in [30, 60, 90, 120, 144, 240] {
            var spring = WheelSpring()
            var x: CGFloat = 0, y: CGFloat = 0
            for _ in 0..<7 { spring.add(dx: -12.25, dy: 1.75) }
            for _ in 0..<240 {
                let step = spring.step(dt: 1 / Double(hz))
                x += step.dx
                y += step.dy
                if step.settled { break }
            }
            XCTAssertEqual(x, -86)
            XCTAssertEqual(y, 12)
            let next = spring.step(dt: 1 / Double(hz))
            XCTAssertTrue(next.settled)
            XCTAssertEqual(next.dx, 0)
            XCTAssertEqual(next.dy, 0)
        }
    }
}
