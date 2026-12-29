import Foundation

/// Reconcile a local row of tab identities with the most recent shared row.
/// The caller applies this plan to a saved session or to the visible tabs.
public enum MirroredTabs {
    /// Where each tab of the new row comes from: one this window has, by
    /// its place in the row it had, or one made for a twin, by its place
    /// among the twins.
    public enum Place: Equatable, Sendable {
        case kept(Int)
        case made(Int)
    }

    /// A window's open tabs, by their twins (nil for one that is the
    /// window's alone: empty, private, or not said yet), set against the
    /// twins as they now are. The twins come in their order, each the
    /// window's own tab for it or one made; a tab whose twin was said and
    /// is gone goes; the window's own tabs, and twins never said, stay,
    /// each after the tab it followed. `gone`: places in `current`.
    public static func plan(_ current: [UUID?], twins: [UUID], known: Set<UUID>) -> (order: [Place], gone: [Int]) {
        var position: [UUID: Int] = [:]
        for (index, id) in twins.enumerated() where position[id] == nil { position[id] = index }
        var held: [Int: Int] = [:]
        // The window's own tabs, by the twin they came after (-1: first).
        var after: [Int: [Int]] = [:]
        var gone: [Int] = []
        var last = -1
        for (index, id) in current.enumerated() {
            if let id, let at = position[id] {
                // One tab for each twin: a second one goes.
                guard held[at] == nil else {
                    gone.append(index)
                    continue
                }
                held[at] = index
                last = at
            } else if let id, known.contains(id) {
                gone.append(index)
            } else {
                after[last, default: []].append(index)
            }
        }
        var order = (after[-1] ?? []).map(Place.kept)
        for at in twins.indices {
            order.append(held[at].map(Place.kept) ?? .made(at))
            order += (after[at] ?? []).map(Place.kept)
        }
        return (order, gone)
    }
}
