import Foundation

/// The journal lists the windows in one application. The oldest window
/// in each profile also uses per-space files for compatibility.
@MainActor
struct WindowRecords {
    var read: () -> [WindowRecord]
    var write: ([WindowRecord], Bool) -> Void

    static var disk: WindowRecords {
        WindowRecords(read: {
            let file = Store.file("windows.json")
            guard let data = try? Data(contentsOf: file) else { return [] }
            if let records = decode(data) { return records }
            // A damaged journal can be the only remaining copy of tabs
            // from other windows. Keep it and try the last readable backup.
            let recovered = Store.recover(file) { decode($0) != nil }
            return recovered.flatMap(decode) ?? []
        }, write: { records, now in
            Disk.write(Store.file("windows.json"), now: now) { try? JSONEncoder().encode(records) }
        })
    }

    private nonisolated static func decode(_ data: Data) -> [WindowRecord]? {
        try? JSONDecoder().decode([WindowRecord].self, from: data)
    }
}
