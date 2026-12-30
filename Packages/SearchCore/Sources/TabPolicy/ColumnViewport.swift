import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A scroll window in sixths of the viewport. Its units are independent
/// of the tab models, the window and the direction of the gesture.
public enum ColumnViewport {
    /// The room a scrolled column draws its rows for: its own height, or
    /// a tall window's before it is measured.
    public static func windowRoom(_ height: CGFloat) -> CGFloat {
        height.isFinite && height > 100 ? height : 1200
    }

    static let stepsPerRoom = 6

    /// How far the scroll moves before the window drawn moves with it: a
    /// sixth of the room, a few rows made and a few let go each time.
    /// Half a room made a dozen at once, ~140 ms at 400 tabs.
    public static func windowStep(_ room: CGFloat) -> CGFloat { room / CGFloat(stepsPerRoom) }

    /// One window for both directions. The extra room lets the scroll
    /// reverse without remaking the same groups. Move only the edge the
    /// scroll reaches, and keep a single step ahead of either edge.
    public static func drawingWindow(at top: Int, previous: Range<Int>?) -> Range<Int> {
        // The top is rounded down, so the bottom can be in the next step.
        let needed = (top - 1)..<(top + stepsPerRoom + 2)
        // A non-adjacent jump starts with just the destination.
        guard let previous, needed.lowerBound >= previous.lowerBound - 1,
              needed.upperBound <= previous.upperBound + 1 else { return needed }
        let capacity = needed.count + stepsPerRoom
        if needed.lowerBound < previous.lowerBound {
            return needed.lowerBound..<min(previous.upperBound, needed.lowerBound + capacity)
        }
        if needed.upperBound > previous.upperBound {
            return max(previous.lowerBound, needed.upperBound - capacity)..<needed.upperBound
        }
        return previous
    }
}

/// A group can occupy several screens. Keep its heading and wash,
/// leaving the exact space of each run of rows outside both bands.
/// Indices and steps stay those of the full group for a drag.
public struct GroupWindow: Sendable {
    // Keep a smaller group together. Recycling rows within it costs
    // more than it saves when the two bands can cover it already.
    public static func needed(height: CGFloat, room: CGFloat) -> Bool {
        let scroll = 2 * room + ColumnViewport.windowStep(room)
        let neighbours = 2 * room
        return height > scroll + neighbours
    }

    public private(set) var slots: [(index: Int, above: CGFloat)] = []
    public private(set) var trailing: CGFloat = 0

    public init(steps: [CGFloat], top: CGFloat, gap: CGFloat, bands: [(CGFloat, CGFloat)], held: Int? = nil) {
        var y = top
        for (index, step) in steps.enumerated() {
            if bands.isEmpty || index == held || bands.contains(where: { y + step - gap >= $0.0 && y <= $0.1 }) {
                slots.append((index, trailing))
                trailing = 0
            } else {
                trailing += step
            }
            y += step
        }
    }

    // The stack supplies the gap before a missing run unless there
    // are no rows at all. A ghost takes the run above itself instead.
    public func bottom(gap: CGFloat, ghost: Bool) -> CGFloat {
        if ghost { return 0 }
        return slots.isEmpty ? max(0, trailing - gap) : trailing
    }
}
