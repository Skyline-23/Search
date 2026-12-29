import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Distances in the row's own coordinates. A paired tab occupies one
/// slot but can be taller than each of its neighbours.
public enum TabPlacement {
    /// The middle of a row down the column, this share of its height above
    /// and below its centre, is what takes a tab onto it. The rest of the row
    /// is where the carried tab goes past it to move a place (see
    /// TabPlacement.slot(pointer:)), which waits for the hand to be through it.
    public static let ontoShare: CGFloat = 0.25

    /// Where the item at `index` starts in the row: the places before it.
    public static func leading(of index: Int, in steps: [CGFloat]) -> CGFloat {
        steps.prefix(max(0, index)).reduce(0, +)
    }

    /// The place for the item at `index` with its leading edge at `edge`:
    /// past a neighbour once it has come half that neighbour's place, going
    /// either way. With every place the same, that is a move each half step,
    /// as it always was; a pair is passed at its middle, not after a tab's
    /// length.
    public static func slot(at edge: CGFloat, carrying index: Int, in steps: [CGFloat]) -> Int {
        slot(edge, carrying: index, in: steps, through: 0.5, inset: 0)
    }

    /// The place for the item at `index` with the hand at `pointer` along
    /// the row (in the same measure as `steps`): past a neighbour only once
    /// the hand is through its middle, the part of it that takes the tab
    /// onto it (ontoShare), so there is a moment over each where
    /// letting go would split the two.
    public static func slot(pointer: CGFloat, carrying index: Int, in steps: [CGFloat]) -> Int {
        guard steps.indices.contains(index) else { return index }
        return slot(pointer, carrying: index, in: steps, through: 0.5 + ontoShare, inset: steps[index])
    }

    /// The carried item is absent from the candidate slots. Skip its
    /// index while walking, without copying the array for every event.
    private static func slot(_ position: CGFloat, carrying index: Int, in steps: [CGFloat],
                             through: CGFloat, inset: CGFloat) -> Int {
        guard steps.indices.contains(index) else { return index }
        func step(_ slot: Int) -> CGFloat { steps[slot < index ? slot : slot + 1] }
        var slot = index
        var before = leading(of: index, in: steps)
        while slot < steps.count - 1, position > before + inset + step(slot) * through {
            before += step(slot)
            slot += 1
        }
        while slot > 0, position < before - step(slot - 1) * through {
            slot -= 1
            before -= step(slot)
        }
        return slot
    }

    /// How near the edge it starts.
    private static let zone: CGFloat = 44

    /// How hard the hand pulls the list, from -1 (toward its start, held at
    /// that edge or past it) to 1 (toward its end), for the hand at `hand`
    /// in the scroll view's own space. Eased: barely at the zone's inner
    /// side, so it starts gently. Nothing outside the list across its
    /// width, so a row lifted out to the side, over the page, leaves it.
    public static func pull(hand: CGPoint, in frame: CGRect, vertical: Bool, flipped: Bool) -> CGFloat {
        let across = vertical ? (frame.minX...frame.maxX) : (frame.minY...frame.maxY)
        guard across.contains(vertical ? hand.x : hand.y) else { return 0 }
        let along = vertical ? hand.y : hand.x
        let low = vertical ? frame.minY : frame.minX
        let high = vertical ? frame.maxY : frame.maxX
        let fromLow = along - low, fromHigh = high - along
        func strength(_ distance: CGFloat) -> CGFloat {
            let near = min(1, max(0, 1 - distance / zone))
            return near * near
        }
        // The start of a list is its top: the low edge in a flipped view.
        let atStart = vertical && !flipped ? fromHigh : fromLow
        let atEnd = vertical && !flipped ? fromLow : fromHigh
        if atStart < zone, atStart <= atEnd { return -strength(atStart) }
        if atEnd < zone { return strength(atEnd) }
        return 0
    }
}
