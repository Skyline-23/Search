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

    /// A partially visible step at the bottom, plus one on either side.
    private static let margin = 3

    /// Save up to one more room when scrolling back over the same rows.
    /// A gesture can move several steps in one update. Keep the old window
    /// if the viewports overlap and their union still fits the same budget.
    public static func drawingWindow(at top: Int, previous: Range<Int>?, within bounds: Range<Int>? = nil) -> Range<Int> {
        let needed = (top - 1)..<(top + stepsPerRoom + 2)
        let visible = bounds.map { needed.clamped(to: $0) } ?? needed
        guard let previous else { return visible }
        let old = bounds.map { previous.clamped(to: $0) } ?? previous
        let capacity = needed.count + stepsPerRoom
        let union = min(old.lowerBound, visible.lowerBound)..<max(old.upperBound, visible.upperBound)
        if union.count <= capacity, old.clamped(to: visible).count > margin { return union }

        // Move just the leading edge for a single step. Larger jumps with
        // no shared rows in view start again at the destination.
        guard visible.lowerBound >= old.lowerBound - 1,
              visible.upperBound <= old.upperBound + 1 else { return visible }
        if visible.lowerBound < old.lowerBound {
            return visible.lowerBound..<min(old.upperBound, visible.lowerBound + capacity)
        }
        if visible.upperBound > old.upperBound {
            return max(old.lowerBound, visible.upperBound - capacity)..<visible.upperBound
        }
        return old
    }

    /// Clip both ends to actual content. Off-column steps would otherwise
    /// count towards the reversal budget when selecting a tab near an end.
    public static func scrolling(offset: CGFloat, height: CGFloat, total: CGFloat,
                                 previous: Range<Int>?) -> Range<Int> {
        let step = windowStep(windowRoom(height))
        let top = Int(exactly: (offset / step).rounded(.down)) ?? 0
        guard height.isFinite, total > 0, let end = Int(exactly: (total / step).rounded(.up)) else {
            return drawingWindow(at: top, previous: previous)
        }
        return drawingWindow(at: top, previous: previous, within: 0..<end)
    }

    /// A space arrives centred on the selection. Within a space SwiftUI
    /// scrolls only as far as necessary to reveal it. Cover that leading
    /// or trailing edge when the selection is outside the scrolling band.
    public static func destination(for active: CGRect, room: CGFloat, total: CGFloat,
                                   scrolling: (CGFloat, CGFloat)?) -> (CGFloat, CGFloat) {
        let step = windowStep(room)
        let top = Int(exactly: ((active.midY - room / 2) / step).rounded(.down)) ?? 0
        let centred = drawingWindow(at: top, previous: nil)
        var lo = max(0, min(CGFloat(centred.lowerBound) * step, total - room))
        var hi = min(total, max(CGFloat(centred.upperBound) * step, room))
        if let (start, end) = scrolling {
            if active.minY < start { hi = max(hi, min(total, active.minY + room)) }
            if active.maxY > end { lo = min(lo, max(0, active.maxY - room)) }
        }
        return (min(active.minY, lo), max(active.maxY, hi))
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
