import Foundation

/// The two file formats are independent. Keep their backups, migration
/// from the oldest session and background encoding at the disk boundary.
@MainActor
struct PinFiles {
    let read: () -> Pins.Archive?
    let write: (Pins.Archive) -> Void
    let legacy: () -> [UUID: [PinDef]]
    let readFolders: () -> [UUID: [PinFolder]]
    let writeFolders: ([UUID: [PinFolder]]) -> Void

    static func disk(sessions: any SessionRows, directory: ProfileDirectory) -> Self {
        Self(read: {
            let file = Store.file("pins.json")
            if let data = try? Data(contentsOf: file), let saved = Pins.archive(data) { return saved }
            // An unreadable file or a missing file with backups is
            // recovered before considering the older session format.
            guard FileManager.default.fileExists(atPath: file.path) || !Backups.copies(of: file.lastPathComponent).isEmpty,
                  let data = Store.recover(file, reads: { Pins.archive($0) != nil }) else { return nil }
            return Pins.archive(data)
        }, write: { archive in
            Disk.write(Store.file("pins.json")) {
                Pins.encode(bySpace: archive.bySpace, shared: archive.shared[Profile.personalID] ?? [],
                            others: archive.shared.filter { $0.key != Profile.personalID })
            }
        }, legacy: {
            var bySpace: [UUID: [PinDef]] = [:]
            for space in directory.allSpaces() {
                let pins = sessions.read(space.id).tabs.compactMap { entry -> PinDef? in
                    guard let letter = entry.pin else { return nil }
                    return PinDef(id: entry.pinID ?? UUID(), letter: letter, home: entry.home ?? entry.url,
                                  title: entry.title, name: entry.name)
                }
                if !pins.isEmpty { bySpace[space.id] = pins }
            }
            return bySpace
        }, readFolders: {
            PinFolders.read(Store.file("pin-folders.json"))
        }, writeFolders: { folders in
            Disk.write(Store.file("pin-folders.json")) { PinFolders.encode(folders) }
        })
    }
}
