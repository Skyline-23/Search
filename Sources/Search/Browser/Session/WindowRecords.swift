import Foundation

/// The journal lists the windows in one application. The oldest window
/// in each profile also uses per-space files for compatibility.
@MainActor
protocol WindowRecords {
    func read() -> [WindowRecord]
    func write(_ records: [WindowRecord], _ now: Bool)
}

struct DiskWindowRecords: WindowRecords {
    let file: URL
    let writer: FileWriter

    func read() -> [WindowRecord] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        if let records = Self.decode(data) { return records }
        // A damaged journal can be the only remaining copy of tabs
        // from other windows. Keep it and try the last readable backup.
        let recovered = writer.recover(file) { Self.decode($0) != nil }
        return recovered.flatMap(Self.decode) ?? []
    }

    func write(_ records: [WindowRecord], _ now: Bool) {
        writer.writeJSON(records, to: file, now: now)
    }

    private nonisolated static func decode(_ data: Data) -> [WindowRecord]? {
        try? JSONDecoder().decode([WindowRecord].self, from: data)
    }
}
