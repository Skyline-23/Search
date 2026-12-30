import Foundation

/// Previous and Next Visited Tab: a jump list of the tabs you were on,
/// walked one press at a time with nothing on screen. Unlike a quick ⌃Tab,
/// which goes back to the tab before and then comes again, a second press
/// goes one further back. A tab is in the trail once, where you last were on it,
/// so back walks to tabs further away rather than between the same two.
/// Going to a tab any other way after walking back drops the steps ahead,
/// as a page's Back and Forward do.
public struct TabJumps: Sendable {
    public init() {}

    private(set) var trail: [UUID] = []
    /// Where the tab on screen is in the trail.
    private(set) var index = -1
    static let limit = 100

    /// A tab gone to. One reached by `step` is already where the trail is,
    /// and changes nothing.
    public mutating func visit(_ id: UUID) {
        if trail.indices.contains(index), trail[index] == id { return }
        if index + 1 < trail.count { trail.removeSubrange((index + 1)...) }
        if let earlier = trail.firstIndex(of: id) { trail.remove(at: earlier) }
        trail.append(id)
        if trail.count > Self.limit { trail.removeFirst(trail.count - Self.limit) }
        index = trail.count - 1
    }

    /// The next tab back (or ahead) that `usable` takes: one open in this
    /// window's row. A tab closed, or in another space, is passed over and
    /// kept, for when its space is back. Nil at either end, and the trail
    /// stays where it was. Going to the tab found is then no new visit: it
    /// is already where the trail is.
    public mutating func step(back: Bool, usable: (UUID) -> Bool) -> UUID? {
        let direction = back ? -1 : 1
        var position = index + direction
        while trail.indices.contains(position) {
            let id = trail[position]
            if usable(id) {
                index = position
                return id
            }
            position += direction
        }
        return nil
    }
}
