import Foundation

/// A value copy of the local rows in one profile. The merge never sees a
/// browser, a preference store, a WebKit cookie store or another profile.
struct FolderProfile: Equatable, Sendable {
    let id: UUID
    let home: UUID
    let spaces: [Space]
    let bySpace: [UUID: [PinDef]]
    let shared: [PinDef]
    let folders: [UUID: [PinFolder]]
    let bookmarks: [Bookmark]

    func items(base: [String: String]) -> [String: String] {
        var out = SyncItems.spaces(spaces, base: base)
        out.merge(SyncItems.pins(bySpace: bySpace, shared: shared, base: base)) { a, _ in a }
        out.merge(SyncItems.pinFolders(folders)) { a, _ in a }
        out.merge(SyncItems.bookmarks(bookmarks)) { a, _ in a }
        return out
    }

    /// The merged items made so: spaces first, so pins have their space;
    /// then each space's folders, so pins land in theirs at once.
    func applying(_ live: [String: String]) -> Self {
        let incoming = SyncItems.applySpaces(live, to: spaces, profile: id, home: home)
        let keys = incoming.map(\.id)
        var incomingFolders: [UUID: [PinFolder]] = [:]
        var localPins: [UUID: [PinDef]] = [:]
        for key in keys {
            let rows = SyncItems.applyPinFolders(live, space: key, local: folders[key] ?? [])
            let clean = PinTree.sanitized(rows)
            if !clean.isEmpty { incomingFolders[key] = clean }
            localPins[key] = bySpace[key] ?? []
        }
        let pins = SyncItems.applyPins(live, spaces: keys, local: localPins, localShared: shared)
        return Self(id: id, home: home, spaces: incoming, bySpace: pins.bySpace, shared: pins.shared,
                    folders: incomingFolders, bookmarks: SyncItems.applyBookmarks(live))
    }
}

extension SyncLibrary {
    func snapshot(_ profile: Profile) -> FolderProfile {
        let spaces = directory.spaces(of: profile.id)
        var bySpace: [UUID: [PinDef]] = [:]
        var folders: [UUID: [PinFolder]] = [:]
        for space in spaces {
            let defs = pins.defs(space.id)
            if !defs.isEmpty { bySpace[space.id] = defs }
            let kept = pins.folders(space.id)
            if !kept.isEmpty { folders[space.id] = kept }
        }
        return FolderProfile(id: profile.id, home: profile.home, spaces: spaces, bySpace: bySpace,
                             shared: pins.shared(profile.id), folders: folders,
                             bookmarks: directory.libraries.bookmarks(profile.id).roots)
    }

    /// Window handoff and persistence still belong to the receiving
    /// application. Use the same removal path as a local deletion.
    func adopt(_ profile: FolderProfile, replacing local: [Space]) {
        let id = profile.id
        let spaces = profile.spaces
        for gone in local where !spaces.contains(where: { $0.id == gone.id }) {
            remove(gone, from: id)
        }
        if spaces != directory.spaces(of: id) {
            // The order is the one merged, wherever the home is in it.
            preferences.store.set(true, forKey: "spaces.orderKept")
            directory.save(spaces, profile: id)
        }

        for space in spaces {
            let rows = profile.folders[space.id] ?? []
            if rows != pins.folders(space.id) { pins.setFolders(space.id, rows, from: nil) }
        }
        pins.adopt(profile.bySpace, in: spaces.map(\.id), shared: profile.shared, profile: id)
        directory.libraries.bookmarks(id).adopt(profile.bookmarks)
    }
}
