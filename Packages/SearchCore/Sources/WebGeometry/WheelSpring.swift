import Foundation

/// A critically damped wheel spring. Rates and positions are in page
/// points so the display clock and native event synthesis can stay outside.
public struct WheelSpring: Sendable {
    /// WebKit moves a wheel line by 40 points (Scrollbar::pixelsPerLineStep).
    public static let line: CGFloat = 40

    struct Axis: Sendable {
        var target: CGFloat = 0
        var moved: CGFloat = 0
        var velocity: CGFloat = 0
        var done: CGFloat = 0

        mutating func add(_ delta: CGFloat) {
            if (target - moved) * delta < 0 {
                target = moved
                velocity = 0
            }
            target += delta
        }

        mutating func advance(dt: CGFloat, frequency: CGFloat, decay: CGFloat) {
            let offset = moved - target
            let c = velocity + frequency * offset
            moved = target + (offset + c * dt) * decay
            velocity = (velocity - frequency * c * dt) * decay
        }

        var settled: Bool { abs(target - moved) < 0.75 && abs(velocity) < 15 }

        mutating func emit(finish: Bool) -> CGFloat {
            if finish {
                moved = target
                velocity = 0
            }
            let delta = moved.rounded() - done
            done += delta
            return delta
        }
    }

    private(set) var x = Axis()
    private(set) var y = Axis()

    public init() {}

    public mutating func add(dx: CGFloat, dy: CGFloat) {
        x.add(dx)
        y.add(dy)
    }

    /// Clamp elapsed time to the 30–240 Hz range. After a main-thread
    /// stall the page should not jump through the rest of a notch (#1979).
    public mutating func step(dt elapsed: TimeInterval) -> (dx: CGFloat, dy: CGFloat, settled: Bool) {
        let dt = CGFloat(min(max(1.0 / 240, elapsed), 1.0 / 30))
        let frequency: CGFloat = 1.0 / 0.042
        let decay = exp(-frequency * dt)
        x.advance(dt: dt, frequency: frequency, decay: decay)
        y.advance(dt: dt, frequency: frequency, decay: decay)
        let settled = x.settled && y.settled
        return (x.emit(finish: settled), y.emit(finish: settled), settled)
    }
}
