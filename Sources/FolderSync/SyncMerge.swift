import Foundation

// The merge behind Sync (see Sync.swift): plain values in, plain values out,
// nothing read or written here, so every rule can be tested on its own.
//
// What is synced is a flat map of items, key → a small JSON text. Each Mac
// keeps, for every item, the value it last agreed on with a stamp (when it
// was set, in seconds) and the device that set it; a deletion is the same
// entry with no value, a tombstone, so "gone" travels as surely as "changed".
//
// A pass on one Mac:
//   1. stamp: the items as this Mac has them now, compared with what it last
//      agreed (its base). What differs is an edit made here since, stamped
//      later than anything it has seen (so a Mac whose clock runs behind
//      still wins over a value it already saw); what it agreed on and no
//      longer has is a tombstone. A first pass (no base: joining) stamps 0,
//      so what is already in the folder wins where both have the same item
//      and nothing here is lost where only this Mac has it.
//   2. merge: this map and every other Mac's file, item by item, the latest
//      stamp winning, then the device id, then a tombstone, then the larger
//      text — the same answer on every Mac whatever order it reads them in.
//   3. what changed is applied here, and the merged map is the new base and
//      this Mac's own file.
//
// Items this build can't read (a newer Search's, a damaged one) are carried
// along untouched and never turned into tombstones.

package struct SyncEntry: Codable, Equatable, Sendable {
    /// The item's JSON; nil for one deleted.
    package let v: String?
    /// When it was set, seconds since 1970 — or later, see `SyncMerge.stamp`.
    package let t: Double
    /// The device that set it.
    package let d: String

    package init(v: String?, t: Double, d: String) {
        self.v = v
        self.t = t
        self.d = d
    }
}

/// One Mac's file in one scope's folder: only that Mac writes it.
package struct SyncFile: Codable, Equatable, Sendable {
    package let format: Int
    package let device: String
    /// The Mac's name, for Settings to say who was last seen.
    package let name: String?
    /// "app", or "profile-<id>": a file in the wrong folder is not read.
    package let scope: String
    package let written: Double
    package fileprivate(set) var items: [String: SyncEntry]

    package init(format: Int, device: String, name: String?, scope: String, written: Double, items: [String: SyncEntry]) {
        self.format = format
        self.device = device
        self.name = name
        self.scope = scope
        self.written = written
        self.items = items
    }
}

package enum SyncMerge {
    /// The file format. A file of another is passed over, not misread.
    package static let format = 1
    /// How long a deletion is remembered: a Mac away longer than this may
    /// bring back what was deleted meanwhile, and nothing worse.
    static let tombstoneLife: Double = 365 * 24 * 60 * 60

    /// Whether `a` beats `b` for the same item. Total and the same on every
    /// Mac: two Macs that read the same files agree.
    static func wins(_ a: SyncEntry, over b: SyncEntry) -> Bool {
        if a.t != b.t { return a.t > b.t }
        if a.d != b.d { return a.d > b.d }
        switch (a.v, b.v) {
        case (nil, nil): return false
        case (nil, _): return true
        case (_, nil): return false
        case let (x?, y?): return x > y
        }
    }

    /// Every map's items, the winner of each.
    static func merge(_ maps: [[String: SyncEntry]]) -> [String: SyncEntry] {
        var out: [String: SyncEntry] = [:]
        for map in maps {
            for (key, entry) in map {
                if let held = out[key], !wins(entry, over: held) { continue }
                out[key] = entry
            }
        }
        return out
    }

    /// The items as this Mac has them now (`current`), written over what it
    /// last agreed (`base`). `understood` says which of base's items this
    /// build can read: only those can be found missing and deleted.
    /// `joining`: this Mac's first pass with a folder other Macs already
    /// use — its items are stamped 0, so theirs win where both have one.
    static func stamp(current: [String: String], base: [String: SyncEntry], device: String, now: Double,
                      joining: Bool = false,
                      understood: (String, String) -> Bool = { _, _ in true }) -> [String: SyncEntry] {
        // Later than anything seen, whatever this Mac's clock says.
        let clock = joining ? 0 : max(now, (base.values.map(\.t).max() ?? 0) + 0.001)
        var out = base
        for (key, value) in current where base[key]?.v != value {
            out[key] = SyncEntry(v: value, t: clock, d: device)
        }
        // A whole kind gone at once — every bookmark, every pin — is a file
        // that didn't read or a browser reset, far likelier than a choice:
        // those are not deleted everywhere, they come back from the folder.
        var lost = Set(wholeKinds.filter { kind in
            !current.keys.contains { $0.hasPrefix(kind) }
                && base.filter { $0.key.hasPrefix(kind) && $0.value.v != nil }.count >= wholeKindFloor
        })
        for (kind, with) in lostWith where lost.contains(with) { lost.insert(kind) }
        for (key, entry) in base {
            guard let value = entry.v, current[key] == nil, understood(key, value),
                  !lost.contains(where: { key.hasPrefix($0) }) else { continue }
            out[key] = SyncEntry(v: nil, t: clock, d: device)
        }
        return out
    }

    /// One pass, as every Mac runs it: this Mac's items stamped over its
    /// base (nil before its first pass), merged with the other Macs' maps,
    /// old deletions forgotten. What comes back is the new base, this Mac's
    /// file, and — its live items — what this Mac should now have.
    package static func pass(current: [String: String], base: [String: SyncEntry]?, theirs: [[String: SyncEntry]],
                     device: String, now: Double,
                     understood: (String, String) -> Bool = { _, _ in true }) -> [String: SyncEntry] {
        let mine = stamp(current: current, base: base ?? [:], device: device, now: now,
                         joining: base == nil && !theirs.isEmpty, understood: understood)
        return prune(merge([mine] + theirs), now: now)
    }

    /// The kinds of item whose vanishing all at once is not taken as their
    /// deletion (see `stamp`), and how many there must have been.
    static let wholeKinds = ["bm:", "kids:", "pin:", "order:pins:", "title:pin:", "space:", "pinfolder:"]
    static let wholeKindFloor = 5
    /// Kinds that go with another: when every pin vanishes at once, which
    /// folder each was in is not deleted either, nor the folders' order
    /// with the folders.
    static let lostWith = ["infolder:": "pin:", "pinfolders:": "pinfolder:"]

    /// The items that are there, without the tombstones.
    package static func live(_ map: [String: SyncEntry]) -> [String: String] {
        map.compactMapValues(\.v)
    }

    /// Deletions older than `tombstoneLife` forgotten.
    static func prune(_ map: [String: SyncEntry], now: Double) -> [String: SyncEntry] {
        map.filter { $0.value.v != nil || $0.value.t >= now - tombstoneLife }
    }

    /// Another Mac's file, if it is one this build can read for this scope:
    /// damaged, foreign, other-format and wrong-folder files are nil, and an
    /// entry with a stamp that is not a number is left out.
    package static func decode(_ data: Data, scope: String) -> SyncFile? {
        guard var file = try? JSONDecoder().decode(SyncFile.self, from: data),
              file.format == format, file.scope == scope, !file.device.isEmpty
        else { return nil }
        file.items = file.items.filter { $0.value.t.isFinite && $0.value.t >= 0 && !$0.value.d.isEmpty }
        return file
    }

    package static func encode(_ file: SyncFile) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(file)
    }

    /// A value as an item's text: sorted keys, so the same value is always
    /// the same text and "changed" means changed.
    package static func text<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }

    package static func value<T: Decodable>(_ type: T.Type, _ text: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(text.utf8))
    }

    /// A list's order applied to the ids that are there: the order's first,
    /// as it has them, then the rest in `fallback`'s order, then any left by
    /// id — so an item added on one Mac while another reordered is kept, at
    /// the end, and every Mac ends with the same list.
    package static func ordered(_ ids: Set<String>, order: [String], fallback: [String] = []) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for id in order + fallback where ids.contains(id) && !seen.contains(id) {
            out.append(id)
            seen.insert(id)
        }
        return out + ids.subtracting(seen).sorted()
    }
}
