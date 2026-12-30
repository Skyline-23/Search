import Foundation

/// The order of visits and the order of cards are different. A link
/// opened behind a page gets a card but is never a previous visit.
public struct TabRecency: Sendable {
    public private(set) var recent: [UUID] = []
    private var used: [UUID] = []
    private var checkedRevision: UUID?

    public init() {}

    /// The order changes every hop. Membership needs to be checked only
    /// when the rows have changed. A caller with no revision (the small
    /// windows) supplies all of its live IDs on every visit.
    public mutating func leave(_ id: UUID, revision: UUID?, alive: (UUID) -> Bool) {
        if revision == nil || checkedRevision != revision {
            recent.removeAll { !alive($0) }
            used.removeAll { !alive($0) }
        }
        Self.promote(id, in: &recent)
        Self.promote(id, in: &used)
        checkedRevision = alive(id) ? revision : nil
    }

    private static func promote(_ id: UUID, in order: inout [UUID]) {
        guard order.first != id else { return }
        if let previous = order.firstIndex(of: id) { order.remove(at: previous) }
        order.insert(id, at: 0)
    }

    public mutating func openedBehind(_ id: UUID) {
        Self.promote(id, in: &used)
        checkedRevision = nil
    }

    public func lastLeft(among row: Set<UUID>, other id: UUID?) -> UUID? {
        recent.first { $0 != id && row.contains($0) }
    }

    public func cards(row: [UUID], current: UUID?, behindFirst: Bool, limit: Int) -> [UUID] {
        guard limit > 0 else { return [] }
        let valid = Set(row)
        let back = behindFirst ? nil : lastLeft(among: valid, other: current)
        var seen: Set<UUID> = []
        var result: [UUID] = []
        for group in [[current, back].compactMap({ $0 }), used, row] {
            for id in group where valid.contains(id) && seen.insert(id).inserted {
                result.append(id)
                if result.count == limit { return result }
            }
        }
        return result
    }
}
