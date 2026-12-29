import Foundation

// Pinned tabs are the same in every window: pinned, unpinned, moved,
// relettered or renamed in one, so they are in the others. Each window holds
// its own tab for each pin — its own page, wherever you took it — and only
// what makes the pin a pin is shared: its letter, its name, the page it was
// pinned at, its place among the pins. Per space, as the pins always were.
// With Same tabs in every window › Move the page to the window you're
// using, a pin's page is one for every window on its space instead, and
// goes to the window it's picked in (Twins.peers, Twins.takeLivePage).
//
// pins.json holds them. The oldest window's session file keeps its pins as
// it always did, so 1.0.3 finds them there; the first launch of 1.0.4 takes
// them from there.
//
// Beside the spaces' pins, the ones every space shows first, while Settings ›
// Tabs › Pins in every space is on: Arc's favourites, above every space.
// pins.json keeps them under "shared", which 1.0.4 reads as no space and
// passes over; another profile's (see Profiles.swift) under "shared:<id>".

struct PinDef: Codable, Equatable {
    var id: UUID
    var letter: String
    /// The page it was pinned at (see Browser.goHome).
    var home: String
    var title: String
    var name: String?
    /// A row, not a square (see Tab.listed). Nil rather than false, so a
    /// pins file with no rows in it is written as it always was.
    var listed: Bool? = nil
    /// The folder among the pinned rows that holds it (see PinFolders.swift),
    /// nil at the top of them. Written only when it is in one, so the file
    /// is unchanged for anyone with no folders.
    var folder: UUID? = nil
    /// The Split View it was pinned in, with the other pins that share it
    /// (see Browser.pin). Written only for those, so the file is
    /// unchanged for anyone who never pins one.
    var pair: UUID? = nil
    /// The title is the pin's own (Tab.pinTitle): kept wherever the pin
    /// goes, never the title of the last page it showed, as every pin's
    /// was until idea 937. Nil for a pin written before, whose title is
    /// taken once more from its pinned page, then kept.
    var titled: Bool? = nil
    /// The pinned Split View's layout, its pages stacked as well as side by
    /// side (TabSplit.lanes), on its first pin only and only for those: a
    /// row of pages is drawn from the pins alone, as it always was. One kept
    /// in every space has it however its pages lie, its sizes with it, for
    /// every space to make it from (#2663).
    var shape: PairShape? = nil
}

/// A pinned split's layout (see TabSplit): the way its lanes go, how many
/// pages each holds, and their shares.
struct PairShape: Codable, Equatable {
    var axis: TabSplit.Axis
    var lanes: [Int]
    var sizes: [Double]
    var across: [Double]
}

@MainActor
enum Pins {
    /// A space's pins changed in one window; the others follow.
    static let changed = Notification.Name("SearchPinsChanged")

    /// Where pins.json keeps the shared pins, beside the spaces' ids.
    nonisolated static let sharedKey = "shared"

    // MARK: - the two lists, worked out

    /// A space's own pin, shown by every space from now on: at the end of
    /// the shared ones.
    nonisolated static func share(_ id: UUID, own: [PinDef], shared: [PinDef]) -> (own: [PinDef], shared: [PinDef]) {
        guard var pin = own.first(where: { $0.id == id }) else { return (own, shared) }
        // Folders are a space's own: a pin every space shows is in none.
        pin.folder = nil
        return (own.filter { $0.id != id }, shared + [pin])
    }

    /// A shared pin kept by one space only: first among its own.
    nonisolated static func unshare(_ id: UUID, own: [PinDef], shared: [PinDef]) -> (own: [PinDef], shared: [PinDef]) {
        guard let pin = shared.first(where: { $0.id == id }) else { return (own, shared) }
        return ([pin] + own, shared.filter { $0.id != id })
    }

    /// A row's pins, as the row has them, into the space's own and the
    /// shared ones, each in the row's order.
    nonisolated static func split(_ defs: [PinDef], shared ids: Set<UUID>) -> (own: [PinDef], shared: [PinDef]) {
        (defs.filter { !ids.contains($0.id) }, defs.filter { ids.contains($0.id) })
    }

    /// What a space's row holds: the shared pins, then its own, while the
    /// shared ones show; its own alone otherwise.
    nonisolated static func row(own: [PinDef], shared: [PinDef], showing: Bool) -> [PinDef] {
        guard showing else { return own }
        let sharedIDs = Set(shared.map(\.id))
        return shared + own.filter { !sharedIDs.contains($0.id) }
    }

    /// What a row's shared pins say the shared list now is: nothing while
    /// they don't show, and nothing from a row that holds none — a row not
    /// yet given them, the switch just turned on, must not wipe them.
    /// Taking the last one out goes through unpin and keepHere, which set
    /// the list themselves.
    nonisolated static func sharedToWrite(_ rowShared: [PinDef], showing: Bool) -> [PinDef]? {
        showing && !rowShared.isEmpty ? rowShared : nil
    }

    struct Archive {
        var bySpace: [UUID: [PinDef]] = [:]
        var shared: [UUID: [PinDef]] = [:]
    }

    /// A single decode serves both local spaces and every profile's
    /// shared list. Earlier versions used "shared" for Personal alone.
    nonisolated static func archive(_ data: Data) -> Archive? {
        guard let saved = try? JSONDecoder().decode([String: [PinDef]].self, from: data) else { return nil }
        var result = Archive()
        for (key, defs) in saved {
            if let space = UUID(uuidString: key) {
                result.bySpace[space] = defs
            } else if !defs.isEmpty {
                if key == sharedKey {
                    result.shared[Profile.personalID] = defs
                } else if key.hasPrefix(sharedKey + ":"), let id = UUID(uuidString: String(key.dropFirst(sharedKey.count + 1))) {
                    result.shared[id] = defs
                }
            }
        }
        return result
    }

    nonisolated static func decode(_ data: Data) -> (bySpace: [UUID: [PinDef]], shared: [PinDef])? {
        archive(data).map { ($0.bySpace, $0.shared[Profile.personalID] ?? []) }
    }

    nonisolated static func sharedLists(_ data: Data) -> [UUID: [PinDef]] {
        archive(data)?.shared ?? [:]
    }

    /// No shared pins, no "shared" key: the file stays what it was for
    /// anyone who never turns them on.
    nonisolated static func encode(bySpace: [UUID: [PinDef]], shared: [PinDef], others: [UUID: [PinDef]] = [:]) -> Data? {
        var out: [String: [PinDef]] = [:]
        for (space, defs) in bySpace { out[space.uuidString] = defs }
        if !shared.isEmpty { out[sharedKey] = shared }
        for (profile, defs) in others where !defs.isEmpty { out[sharedKey + ":" + profile.uuidString] = defs }
        return try? JSONEncoder().encode(out)
    }
}
