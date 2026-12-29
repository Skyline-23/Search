import Foundation

/// A fresh start drops loose tabs but must preserve the window that owns
/// each retained profile's files, including owners in a different merge.
enum FreshWindows {
    static func retained(_ records: [WindowRecord], spaces: [Space], sessions: [UUID: Session.FreshRow],
                         merging: Bool) -> [WindowRecord] {
        guard let first = records.first else { return [] }
        let profiles = Dictionary(spaces.map { ($0.id, $0.profileID) }, uniquingKeysWith: { first, _ in first })
        let profilesWithKeptTabs = Set(spaces.filter { sessions[$0.id]?.hasUnpinnedTabs == true }.map(\.profileID))
        let firstProfile = profiles[first.space] ?? Profile.personalID
        var owners: [UUID: UUID] = [firstProfile: first.id]
        var kept: Set<UUID> = profilesWithKeptTabs.contains(firstProfile) ? [first.id] : []
        var filtered = [first]
        for var record in records.dropFirst() {
            let profile = profiles[record.space] ?? Profile.personalID
            let ownsFiles = owners[profile] == nil
            if ownsFiles { owners[profile] = record.id }
            var rows: [String: Session.Shape] = [:]
            for (key, row) in record.rows {
                let file = UUID(uuidString: key).flatMap { sessions[$0] }
                if ownsFiles, file != nil { continue }
                rows[key] = Session.fresh(row, discardingTwins: file?.discardedTwins ?? [])
            }
            record.rows = rows
            if (ownsFiles && profilesWithKeptTabs.contains(profile))
                || rows.values.contains(where: { $0.tabs.contains { $0.pin == nil } }) {
                kept.insert(record.id)
            }
            filtered.append(record)
        }

        // A retained window can pull in its profile owner and the other
        // members of its merge. Visit each edge once, even when two groups
        // depend on each other's owners. Keep the original file order.
        var ownersByWindow = [UUID: Set<UUID>]()
        var members = [UUID: [UUID]]()
        var groups = [UUID: Set<UUID>]()
        for record in filtered {
            let profile = profiles[record.space] ?? Profile.personalID
            if let owner = owners[profile], owner != record.id {
                ownersByWindow[record.id, default: []].insert(owner)
            }
            if merging, let group = record.merge {
                members[group, default: []].append(record.id)
                groups[record.id, default: []].insert(group)
            }
        }
        var pending = Array(kept)
        while let id = pending.popLast() {
            for owner in ownersByWindow[id] ?? [] where kept.insert(owner).inserted {
                pending.append(owner)
            }
            for group in groups[id] ?? [] {
                for member in members.removeValue(forKey: group) ?? [] where kept.insert(member).inserted {
                    pending.append(member)
                }
            }
        }
        kept.insert(first.id)
        return filtered.filter { kept.contains($0.id) }
    }
}
