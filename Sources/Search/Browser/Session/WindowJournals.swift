import Foundation

/// Journals last across window replacements, but never across independent
/// application roots. Only an opened profile reads its archive from disk.
@MainActor
final class WindowJournals {
    let backups: Backups
    private var folder: URL { backups.root }
    let writer: FileWriter
    private(set) lazy var closed = ClosedWindows(file: folder.appendingPathComponent("closed-windows.json"), writer: writer)
    private var archives: [UUID: Archive] = [:]

    init(backups: Backups, writer: FileWriter) {
        self.backups = backups
        self.writer = writer
    }

    func archive(for profile: UUID) -> Archive {
        if let archive = archives[profile] { return archive }
        let archive = Archive(file: folder.appendingPathComponent(Archive.fileName(of: profile)), writer: writer)
        archives[profile] = archive
        return archive
    }

    func forgetArchive(profile: UUID) {
        archives.removeValue(forKey: profile)?.retire()
        writer.remove(folder.appendingPathComponent(Archive.fileName(of: profile)))
    }
}
