import Foundation

/// The two file formats are independent. Keep their backups, migration
/// from the oldest session and background encoding at the disk boundary.
@MainActor
protocol PinFiles {
    func read() -> Pins.Archive?
    func write(_ archive: Pins.Archive)
    func legacy() -> [UUID: [PinDef]]
    func readFolders() -> [UUID: [PinFolder]]
    func writeFolders(_ folders: [UUID: [PinFolder]])
}

struct DiskPinFiles: PinFiles {
    let folder: URL
    let writer: FileWriter
    let sessions: any SessionRows
    let spaces: any SpaceReading

    private var pins: URL { folder.appendingPathComponent("pins.json") }
    private var folders: URL { folder.appendingPathComponent("pin-folders.json") }

    func read() -> Pins.Archive? {
        if let data = try? Data(contentsOf: pins), let saved = Pins.archive(data) { return saved }
        // Try copies of both unreadable and missing files before migrating
        // pins from an old session. A new profile has neither.
        return writer.recover(pins) { Pins.archive($0) != nil }.flatMap(Pins.archive)
    }

    func write(_ archive: Pins.Archive) {
        writer.write(PinSnapshot(archive: archive), to: pins)
    }

    func legacy() -> [UUID: [PinDef]] {
        var bySpace: [UUID: [PinDef]] = [:]
        for space in spaces.loadLayout().all {
            let pins = sessions.read(space.id).tabs.compactMap { entry -> PinDef? in
                guard let letter = entry.pin else { return nil }
                return PinDef(id: entry.pinID ?? UUID(), letter: letter, home: entry.home ?? entry.url,
                              title: entry.title, name: entry.name)
            }
            if !pins.isEmpty { bySpace[space.id] = pins }
        }
        return bySpace
    }

    func readFolders() -> [UUID: [PinFolder]] {
        PinFolders.read(folders, writer: writer)
    }

    func writeFolders(_ folders: [UUID: [PinFolder]]) {
        writer.write(FolderSnapshot(folders: folders), to: self.folders)
    }
}

private struct PinSnapshot: FileSnapshot {
    let archive: Pins.Archive

    func encoded() -> Data? {
        Pins.encode(bySpace: archive.bySpace, shared: archive.shared[Profile.personalID] ?? [],
                    others: archive.shared.filter { $0.key != Profile.personalID })
    }
}

private struct FolderSnapshot: FileSnapshot {
    let folders: [UUID: [PinFolder]]

    func encoded() -> Data? { PinFolders.encode(folders) }
}
