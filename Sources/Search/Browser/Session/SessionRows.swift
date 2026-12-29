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
    let backups: Backups
    let writer: FileWriter

    /// The first space's is the session there always was; each other space
    /// keeps its own beside it.
    private func file(_ space: UUID) -> URL {
        backups.root.appendingPathComponent(space == Space.firstID ? "session.json" : "session-\(space.uuidString).json")
    }

    /// A space deleted: its file set aside in Backups (see Backups.Going),
    /// so tabs a sync took away, or a slip, can still be found.
    func erase(_ space: UUID, _ going: Backups.Going) {
        guard space != Space.firstID else { return }
        writer.retire(file(space)) { backups.setAside($0, going) }
    }

    func readIfPresent(_ space: UUID) -> Session.Shape? {
        let file = file(space)
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let shape = try? JSONDecoder().decode(Session.Shape.self, from: data) else {
            // A file that's there but won't decode is not the same as no
            // file: something wrote it, and overwriting it on the next save
            // without a trace is how yesterday's tabs actually disappear.
            // Set aside, and the newest copy kept that reads (Backups)
            // brought back in its place.
            let kept = writer.recover(file) { (try? JSONDecoder().decode(Session.Shape.self, from: $0)) != nil }
            return kept.flatMap { try? JSONDecoder().decode(Session.Shape.self, from: $0) }
        }
        return shape
    }

    /// `now` writes on the calling thread. Quitting doesn't wait for a
    /// background queue, and a session handed to one on the way out is a
    /// session that may never reach the disk.
    func write(_ space: UUID, _ value: Session.Shape, _ immediately: Bool) {
        writer.writeJSON(value, to: file(space), now: immediately)
    }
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
