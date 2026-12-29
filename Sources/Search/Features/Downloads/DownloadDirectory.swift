import Foundation

/// One download list per profile within the application. A receipt that
/// arrives after deletion can live with its caller until the transfer ends.
/// The directory must never retain that list or recreate its file (#2118).
@MainActor
final class DownloadDirectory {
    private let folder: URL
    private let writer: FileWriter
    private var active = [UUID: Loot]()
    private var deleted = [UUID: LateArrival]()

    private final class LateArrival {
        weak var list: Loot?
    }

    init(folder: URL, writer: FileWriter) {
        self.folder = folder
        self.writer = writer
    }

    private func file(_ id: UUID) -> URL {
        folder.appendingPathComponent(id == Profile.personalID ? "downloads.json" : "downloads-\(id.uuidString).json")
    }

    func wasDeleted(_ id: UUID) -> Bool { deleted[id] != nil }

    func list(for id: UUID) -> Loot {
        if let list = active[id] { return list }
        if let late = deleted[id] {
            if let list = late.list { return list }
            let list = Loot(file: file(id), writer: writer, persists: false)
            late.list = list
            return list
        }
        let list = Loot(file: file(id), writer: writer)
        active[id] = list
        return list
    }

    func retire(_ id: UUID) {
        guard id != Profile.personalID, deleted[id] == nil else { return }
        deleted[id] = LateArrival()
        active.removeValue(forKey: id)?.retire()
        writer.remove(file(id))
    }
}

extension Fetches {
    /// A profile's history cleared: the source addresses go too, including
    /// downloads that have yet to finish. Keep older ones on a timed clear.
    func forgetAddresses(of profile: UUID, since cutoff: Date? = nil) {
        let list = lists.list(for: profile)
        if let cutoff { list.forgetAddresses(since: cutoff) } else { list.forgetAddresses() }
        for entry in entries where entry.profile == profile {
            if let cutoff, entry.began < cutoff { continue }
            entry.addressForgotten = true
        }
    }

    /// Disallow further writes before any callback can republish the list.
    func retire(profile id: UUID) {
        guard id != Profile.personalID else { return }
        lists.retire(id)
        for entry in entries where entry.profile == id { entry.addressForgotten = true }
        forgetGauge(of: id)
    }
}
