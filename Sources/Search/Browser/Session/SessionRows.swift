import Foundation

/// The first window of a profile uses one file per space. Other windows
/// own their rows in the window journal. Keep both sides replaceable for
/// tests of handoff and deletion without writing the same set of files.
@MainActor
protocol SessionRows {
    func readIfPresent(_ space: UUID) -> Session.Shape?
    func write(_ space: UUID, _ value: Session.Shape, _ immediately: Bool)
    func erase(_ space: UUID, _ reason: Backups.Going)
}

struct DiskSessionRows: SessionRows {
    func readIfPresent(_ space: UUID) -> Session.Shape? { Session.readIfPresent(space: space) }
    func write(_ space: UUID, _ value: Session.Shape, _ immediately: Bool) {
        Session.write(now: immediately, space: space, value)
    }
    func erase(_ space: UUID, _ reason: Backups.Going) { Session.erase(space: space, reason) }
}

extension SessionRows {
    func read(_ space: UUID) -> Session.Shape {
        readIfPresent(space) ?? Session.Shape(tabs: [], active: 0)
    }

    /// Settings › General › Start with a fresh window, at launch, before any
    /// window reads its row: each space's file keeps what you said to keep,
    /// as tabs that close themselves count it (see Closing.swift) — its
    /// pins, their letters, names, homes, whole; the tabs in its groups,
    /// with the groups (Arc's folders come in as groups, and a folder is
    /// never last time's leftovers); and a tab you named — and nothing else.
    /// A Split View pair stays only when both its pages do. No tab is marked
    /// as in front, so the window opens on an empty tab beside the pins (see
    /// Browser.restoreSession).
    func startFresh(spaces: [UUID], mirroring: Bool) -> [UUID: Session.FreshRow] {
        var rows: [UUID: Session.FreshRow] = [:]
        for space in spaces {
            guard let shape = readIfPresent(space) else { continue }
            let left = Session.fresh(shape)
            let discardedTwins = mirroring
                ? Set(shape.tabs.compactMap(\.twinID)).subtracting(left.tabs.compactMap(\.twinID)) : []
            rows[space] = Session.FreshRow(hasUnpinnedTabs: left.tabs.contains { $0.pin == nil }, discardedTwins: discardedTwins)
            if left.tabs.count != shape.tabs.count || shape.active >= 0 {
                write(space, left, true)
            }
        }
        return rows
    }
}
