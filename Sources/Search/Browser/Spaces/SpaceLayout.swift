import Foundation

/// Both the all-profile row and an individual window must see the same
/// home positions. Interpret one pair of snapshots before filtering either.
struct SpaceLayout {
    let all: [Space]
    private let homes: [UUID: UUID]
    private let keepsOrder: Bool

    init(saved: [Space], profiles: [Profile], moved: Bool) {
        let homes = Dictionary(profiles.map { ($0.id, $0.home) }, uniquingKeysWith: { first, _ in first })
        self.homes = homes

        // A move made now marks the file. Older versions recorded a
        // move by putting a non-home space first within a profile (#2737).
        var seen = Set<UUID>()
        keepsOrder = moved || saved.contains { space in
            let id = space.profileID
            guard seen.insert(id).inserted else { return false }
            let fallback = id == Profile.personalID ? Space.firstID : space.id
            return space.id != (homes[id] ?? fallback)
        }

        // A damaged list can have the original home twice, possibly
        // attributed to a different profile. Keep the first one as Personal.
        var spaces = [Space]()
        spaces.reserveCapacity(saved.count)
        var found = false
        for var space in saved {
            if space.isFirst {
                guard !found else { continue }
                found = true
                space.profile = nil
            }
            spaces.append(space)
        }
        let home = homes[Profile.personalID] ?? Space.firstID
        if !found && !spaces.contains(where: { $0.id == home }) {
            spaces.insert(Space.first(), at: 0)
        }
        if !keepsOrder, let index = spaces.firstIndex(where: \.isFirst), index != 0 {
            let original = spaces.remove(at: index)
            spaces.insert(original, at: 0)
        }
        all = spaces
    }

    func spaces(for profile: UUID) -> [Space] {
        ordered(all.filter { $0.profileID == profile }, for: profile)
    }

    func rows() -> [UUID: [Space]] {
        let groups = Dictionary(grouping: all, by: \.profileID)
        guard !keepsOrder else { return groups }
        var result = [UUID: [Space]](minimumCapacity: groups.count)
        for (id, block) in groups { result[id] = ordered(block, for: id) }
        return result
    }

    private func ordered(_ block: [Space], for profile: UUID) -> [Space] {
        guard !keepsOrder, let first = block.first else { return block }
        let home = homes[profile] ?? (profile == Profile.personalID ? Space.firstID : first.id)
        // Preserve the legacy stable partition even for duplicate IDs.
        return block.filter { $0.id == home } + block.filter { $0.id != home }
    }
}

@MainActor
protocol SpaceReading {
    func loadLayout() -> SpaceLayout
}

@MainActor
protocol SpaceStorage: SpaceReading {
    func saveSpaces(_ spaces: [Space]) -> Bool
}

/// Shared by windows of one application. Only the row is cached. Sync and
/// explicit reads still ask the source for the latest files.
@MainActor
final class SpaceRows {
    private let storage: any SpaceReading
    private var cached: (all: [Space], rows: [UUID: [Space]])?

    init(storage: any SpaceReading) { self.storage = storage }

    private func read() -> (all: [Space], rows: [UUID: [Space]]) {
        if let cached { return cached }
        let layout = storage.loadLayout()
        let value = (all: layout.all, rows: layout.rows())
        cached = value
        return value
    }

    var all: [Space] { read().all }

    func spaces(for profile: UUID) -> [Space] { read().rows[profile] ?? [] }

    func fresh() -> [UUID: [Space]] { storage.loadLayout().rows() }

    func invalidate() { cached = nil }
}
