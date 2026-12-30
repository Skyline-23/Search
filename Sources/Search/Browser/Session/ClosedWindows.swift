import Foundation

/// A window closed while others stayed open, kept past the run that closed
/// it: History shows it as "Multiple Tabs (N)", and clicking it brings the
/// window back exactly as it was — its own window, its tabs (pins pinned,
/// never duplicated as ordinary tabs, since restoring goes through the same
/// `Browser(record:)` path a quit-time relaunch already uses).
///
/// Before this, a closed window's tabs lived only in `Windows.closed`, an
/// in-memory list for ⇧⌘T: gone for good once the app quit or crashed,
/// with nothing in History to bring it back.
@MainActor
final class ClosedWindows {
    struct Entry: Codable, Identifiable, Sendable {
        var id: UUID
        var profileID: UUID
        var closedAt: Date
        var tabCount: Int
        var record: WindowRecord
    }

    private let file: URL
    private let writer: FileWriter

    init(file: URL, writer: FileWriter) {
        self.file = file
        self.writer = writer
    }
    /// Old entries fall off the end rather than growing the file forever.
    private let cap = 25

    /// Called where a window actually goes for good (see Browsers.retire).
    func remember(_ record: WindowRecord, profileID: UUID) {
        let tabCount = record.rows.values.reduce(0) { $0 + $1.tabs.count }
        guard tabCount > 0 else { return }
        var entries = all()
        entries.append(Entry(id: record.id, profileID: profileID, closedAt: Date(), tabCount: tabCount, record: record))
        if entries.count > cap { entries.removeFirst(entries.count - cap) }
        write(entries)
    }

    /// Newest first, a profile's own only.
    func all(profileID: UUID) -> [Entry] {
        all().filter { $0.profileID == profileID }.sorted { $0.closedAt > $1.closedAt }
    }

    /// Brings the entry back as its own window — its tabs, its pins, where
    /// it was — and takes it out of History: ⇧⌘T and a History click would
    /// otherwise both offer the same window back.
    func restore(_ id: UUID, in windows: Browsers) {
        guard let entry = take(id) else { return }
        let browser = windows.makeWindow(record: entry.record)
        windows.open(browser, frame: entry.record.rect)
    }

    /// The store side of `restore(_:)`, with no window opened: out of
    /// History once, for ⇧⌘T (Browsers.reopenWindow) too, so History doesn't
    /// offer a window a second time once that's brought it back.
    @discardableResult
    func take(_ id: UUID) -> Entry? {
        var entries = all()
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let entry = entries.remove(at: index)
        write(entries)
        return entry
    }

    /// A profile deleted: its closed windows go with it.
    func forget(profileID: UUID) {
        write(all().filter { $0.profileID != profileID })
    }

    /// Closed windows of `spaces` closed since `cutoff` (nil: all of them),
    /// gone with the history: History no longer offers a window whose pages
    /// were cleared (see Browsers.forgetClosed, the same reasoning).
    func forgetClosed(spaces: Set<UUID>, since cutoff: Date?) {
        write(all().filter { entry in
            !(spaces.contains(entry.record.space) && (cutoff.map { entry.closedAt >= $0 } ?? true))
        })
    }

    /// Read once a run: the History menu asks on every rebuild, and every
    /// change goes through `write`, which keeps this up to date.
    private var cache: [Entry]?

    private func all() -> [Entry] {
        if let cache { return cache }
        let entries = read()
        cache = entries
        return entries
    }

    private func read() -> [Entry] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        if let entries = try? JSONDecoder().decode([Entry].self, from: data) { return entries }
        // A file that's there but won't decode isn't the same as no file:
        // set aside, and the newest readable copy brought back in its place
        // (see Session.readIfPresent, the same reasoning).
        let kept = writer.recover(file) { (try? JSONDecoder().decode([Entry].self, from: $0)) != nil }
        return kept.flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    private func write(_ entries: [Entry]) {
        cache = entries
        writer.writeJSON(entries, to: file, now: true)
    }
}
