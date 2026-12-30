import BookmarkFormat
import Foundation

/// What sync remembers: when each record last changed, its last JSON (in
/// this app's canonical encoding), the server's fields for each record, and
/// the engine's place. CloudKit system fields stay opaque here.
public struct ICloudLedger: Codable, Equatable, Sendable {
    public let device: String
    /// The first full fetch is done: from then on, what changes here goes up.
    public var joined = false
    public var at: [String: Date] = [:]
    public var values: [String: Data] = [:]
    /// Each record's system fields, archived (CKRecord.encodeSystemFields),
    /// so a save isn't taken for a stranger's.
    public var fields: [String: Data] = [:]
    /// CKSyncEngine.State.Serialization, encoded.
    public var state: Data?
    /// Kept by a build that applies pinfolders records. A ledger kept by
    /// one from before (1.0.16) may hold such records, read and set aside:
    /// they are merged in once, before anything goes up (ICloudSync.catchUp).
    /// Optional, so a ledger without it still reads, and an older build
    /// reading this one passes it over.
    public var folders: Bool?
    /// Which Mac kept this ledger: ThisMac.fingerprint, a hash, never the
    /// hardware UUID itself, and never sent anywhere. Optional, so a ledger
    /// from before it still reads.
    public var mac: String?
    /// The spaces, by id, in the last `spaces` list this Mac and iCloud
    /// agreed on (taken from it, or saved in it): the base a conflict over
    /// the list is merged against, so a space added on one Mac isn't taken
    /// away by another Mac's list written before it saw it. Optional, so a
    /// ledger without it still reads; without it there is no merge, and
    /// the latest list wins as before.
    public var spacesAgreed: [UUID]?
    public var bookmarks: BookmarkSync?
    /// The records iCloud hasn't confirmed as they are here. `values` alone
    /// can't say: a value offered is kept at once, so one iCloud refused (a
    /// full iCloud) looked sent, and never went again. Optional, so a ledger
    /// without it still reads (see `unconfirmed`).
    public var unsent: Set<String>?

    public init(device: String = UUID().uuidString, folders: Bool? = nil, mac: String? = nil) {
        self.device = device
        self.folders = folders
        self.mac = mac
    }

    public var deviceKey: String { "device." + device }

    /// This ledger, as `mac`'s own. One that came from another Mac
    /// (Migration Assistant, a backup restored on a new Mac) carries that
    /// Mac's device id, and the two would take each other's tabs for their
    /// own and never see each other: it starts again as a new device,
    /// joining, as turning sync on does. What is on this Mac stays; the
    /// other Mac's record in iCloud is left alone. A ledger from before the
    /// fingerprint is taken as this Mac's.
    public func claimed(by mac: String?) -> ICloudLedger {
        guard let mac, self.mac != mac else { return self }
        if self.mac == nil {
            var mine = self
            mine.mac = mac
            return mine
        }
        return ICloudLedger(folders: true, mac: mac)
    }

    /// Something here, offered: true when it differs from the last JSON
    /// written or read, and is now stamped and due to go up. Nothing before
    /// the first fetch.
    public mutating func offer(_ key: String, _ data: Data, now: Date) -> Bool {
        guard joined, values[key] != data else { return false }
        values[key] = data
        at[key] = now
        return true
    }

    public enum Arrival: Equatable, Sendable {
        /// Ours is newer: ignored, and ours goes up again.
        case stale
        /// Taken: kept, and applied here.
        case taken
    }

    /// A record from iCloud. `canonical` is its JSON as this app writes it.
    public mutating func arrive(_ key: String, canonical: Data, at stamp: Date) -> Arrival {
        if let ours = at[key], ours > stamp, values[key] != nil { return .stale }
        values[key] = canonical
        at[key] = stamp
        return .taken
    }

    /// A save refused because the server has another version: true when
    /// ours is the newer one and goes up again over it.
    public func oursWins(_ key: String, serverAt: Date) -> Bool {
        guard let ours = at[key], values[key] != nil else { return false }
        return ours > serverAt
    }

    public mutating func removed(_ key: String) {
        values[key] = nil
        at[key] = nil
        fields[key] = nil
        unsent?.remove(key)
    }

    /// For a ledger from before `unsent`: the records this Mac may have
    /// written that iCloud never had, by the server's own date in their
    /// fields (none: never saved). One too many costs a save that changes
    /// nothing: it goes up with the date it had, over the version last read
    /// only. Bookmarks need no dates: BookmarkSync keeps what iCloud has.
    public func unconfirmed(modified: (Data) -> Date?) -> Set<String> {
        Set(values.keys.filter { key in
            if BookmarkFormat.bookmarksPart(key) != nil {
                return bookmarks.map { $0.agreed[key] != values[key] } ?? false
            }
            guard key == deviceKey || key == "spaces" || key == "settings"
                    || key.hasPrefix("pins.") || key.hasPrefix("pinfolders.") else { return false }
            guard let saved = fields[key].flatMap(modified) else { return true }
            return (at[key] ?? .distantPast) > saved
        })
    }

    /// Everything forgotten but which device this is.
    public func fresh() -> ICloudLedger { ICloudLedger(device: device, folders: true, mac: mac) }
}
