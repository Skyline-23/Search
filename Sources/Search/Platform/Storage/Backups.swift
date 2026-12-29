import Foundation

/// Copies of the files that hold the shape of somebody's browser, kept in
/// Backups/ beside them (idea 1458: after a restart, three spaces with their
/// pins, folders, groups and tabs were gone, and nothing on the disk said
/// what they had been).
///
///   - Backups/latest/<name>: what was last written to it, the same bytes.
///   - Backups/<yyyy-MM-dd>/<name>: the file as it was before the first
///     time it was replaced that day; the last 14 such days are kept. A
///     loss written over many times since still has yesterday's.
///   - Backups/shrunk/<stem>.<stamp>.json: the file as it was before being
///     replaced by one under a quarter of its size, a full row by an empty
///     one; the last 30 are kept.
///   - Backups/removed/<stem>.<stamp>.json: a space's session file when
///     sync deleted the space (another device's list); the last 30 kept.
///   - Backups/deleted/<stem>.<stamp>.json: the same for a space you
///     deleted yourself, kept 7 days in case it was a slip.
///
/// They hold the addresses of tabs, so they go with what they record:
/// clearing history or signing out of everything empties Backups/ whole
/// (`wipe`), and deleting a profile takes its spaces' copies and every
/// copy of the files all profiles share (`forget`). Backups/ is in
/// Search's own folder only: neither sync (Sync.swift writes its own
/// folder from values, ICloudSync sends records) ever reads it. Time
/// Machine keeps it, as it keeps the files themselves.
///
/// A copy, not a hard link: a link shares the file's bytes, and anything
/// that ever wrote the file in place would spoil its backup with it. A copy
/// per write doubles what a save writes, a few kilobytes as a rule. Nothing
/// here is ever read back except by `restore`, when a file doesn't
/// read.
final class Backups: ProfileFileBackups {
    let root: URL
    private let lock = NSLock()

    init(root: URL) { self.root = root.standardizedFileURL }

    private func owns(_ file: URL) -> Bool {
        file.deletingLastPathComponent().standardizedFileURL.path == root.path
    }

    /// What a file that holds the shape of somebody's browser — spaces,
    /// pins, pin folders, tabs and groups, windows, profiles — held, when it
    /// didn't read (idea 1458): set aside (quarantine), then the newest copy
    /// Backups kept that does read, put back in its place. Nil when there is
    /// none: the caller starts from nothing, as it always did.
    func restore(_ file: URL, reads: (Data) -> Bool) -> Data? {
        guard owns(file) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        Store.quarantine(file)
        for copy in copies(of: file.lastPathComponent) {
            guard let data = try? Data(contentsOf: copy), reads(data) else { continue }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? data.write(to: file, options: .atomic)) != nil else { return data }
            return data
        }
        return nil
    }

    /// The files kept: by their name in the store's folder.
    static func keeps(_ name: String) -> Bool {
        ["spaces.json", "pins.json", "pin-folders.json", "windows.json", "profiles.json", "session.json"].contains(name)
            || (name.hasPrefix("session-") && name.hasSuffix(".json"))
    }

    static let days = 14
    static let most = 30
    /// How long a space you deleted yourself keeps its tabs here.
    static let deletedFor: TimeInterval = 7 * 24 * 3600

    /// Why a space's session file is going (SessionRows.erase).
    enum Going {
        /// Sync deleted the space: kept in removed/.
        case bySync
        /// You deleted it: kept in deleted/ for 7 days.
        case byYou
        /// Gone with its profile, or anything else: not kept.
        case forGood
    }

    var folder: URL { root.appendingPathComponent("Backups", isDirectory: true) }

    /// `file` is about to be replaced by `data`: the copies it calls for,
    /// made. Only for a file of the store's folder that Backups keeps.
    func before(replacing file: URL, bytes size: Int) {
        let name = file.lastPathComponent
        guard Self.keeps(name), owns(file),
              let old = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
        else { return }
        lock.lock()
        defer { lock.unlock() }
        let files = FileManager.default
        let day = folder.appendingPathComponent(today(), isDirectory: true)
        let copy = day.appendingPathComponent(name)
        if !files.fileExists(atPath: copy.path) {
            let fresh = !files.fileExists(atPath: day.path)
            try? files.createDirectory(at: day, withIntermediateDirectories: true)
            keep(file, as: copy)
            if fresh { prune() }
        }
        if old > 1024, size * 4 < old {
            let shrunk = folder.appendingPathComponent("shrunk", isDirectory: true)
            try? files.createDirectory(at: shrunk, withIntermediateDirectories: true)
            keep(file, as: shrunk.appendingPathComponent("\(stem(name)).\(stamp()).json"))
            trim(shrunk)
        }
    }

    /// `file` was just written with `data`: the same bytes kept in
    /// Backups/latest, what a file that stops reading goes back to first.
    /// A file written once (pins.json, as a rule, the day the pins came)
    /// otherwise has no copy of what it holds anywhere but itself.
    func wrote(_ file: URL, _ data: Data) {
        let name = file.lastPathComponent
        guard Self.keeps(name), owns(file) else { return }
        let latest = folder.appendingPathComponent("latest", isDirectory: true)
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: latest, withIntermediateDirectories: true)
        try? data.write(to: latest.appendingPathComponent(name), options: .atomic)
    }

    /// A space's session file, its space deleted: moved here, or for good.
    func setAside(_ file: URL, _ going: Going) {
        guard owns(file), FileManager.default.fileExists(atPath: file.path) else { return }
        lock.lock()
        defer { lock.unlock() }
        let files = FileManager.default
        let into: URL
        switch going {
        case .bySync: into = folder.appendingPathComponent("removed", isDirectory: true)
        case .byYou: into = folder.appendingPathComponent("deleted", isDirectory: true)
        case .forGood:
            try? files.removeItem(at: file)
            return
        }
        try? files.createDirectory(at: into, withIntermediateDirectories: true)
        let to = into.appendingPathComponent("\(stem(file.lastPathComponent)).\(stamp()).json")
        if (try? files.moveItem(at: file, to: to)) == nil { try? files.removeItem(at: file) }
        trim(into)
        expireDeleted(now: Date())
    }

    /// Everything kept, gone: history cleared, or signed out of everything.
    /// What is being written as this runs lands in the folder made again.
    func wipe() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: folder)
        // And the files set aside for not reading (Store.quarantine): they
        // hold the same rows.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        where unreadable(name) != nil || stray(name) {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    // A write killed before its rename (FileWriter.write) leaves
    // `.<name>.<turn>.writing` with the same rows, and Clear History should
    // take it too. One untouched for a minute is a dead run's: a
    // write of this one fills its own in well under that, and losing it
    // would lose the write.
    private func stray(_ name: String) -> Bool {
        guard name.hasSuffix(".writing"),
              let changed = (try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(name).path))?[.modificationDate] as? Date
        else { return false }
        return changed < Date().addingTimeInterval(-60)
    }

    /// History cleared from `cutoff` on (#1835): the day folders from the
    /// cutoff's day onward, and latest/ and shrunk/, which may hold rows of
    /// any time since. Older days stay, with what they held before.
    func wipe(since cutoff: Date, calendar: Calendar = .current) {
        lock.lock()
        defer { lock.unlock() }
        let files = FileManager.default
        let first = Self.day(of: cutoff, calendar: calendar)
        for folder in dayFolders() where folder.lastPathComponent >= first {
            try? files.removeItem(at: folder)
        }
        for sub in ["latest", "shrunk"] {
            try? files.removeItem(at: folder.appendingPathComponent(sub, isDirectory: true))
        }
    }

    /// How many copies of a bookmarks list Replace Bookmarks… keeps.
    static let bookmarkCopies = 5

    /// A profile's bookmarks just before Replace Bookmarks… takes their
    /// place: kept as Backups/<list>.<stamp>.json, the last five of each
    /// list, so a wrong file chosen doesn't lose them for good.
    @discardableResult
    func keepBookmarks(_ data: Data, list fileName: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let prefix = stem(fileName) + "."
        let copy = folder.appendingPathComponent(prefix + stamp() + ".json")
        guard (try? data.write(to: copy, options: .atomic)) != nil else { return nil }
        for old in bookmarkCopies(prefix).dropFirst(Self.bookmarkCopies) { try? files.removeItem(at: old) }
        return copy
    }

    /// A bookmarks list's copies, newest first.
    func bookmarkCopies(of fileName: String) -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return bookmarkCopies(stem(fileName) + ".")
    }

    /// A profile deleted: the copies of its bookmarks go with it.
    func forgetBookmarks(of fileName: String) {
        lock.lock()
        defer { lock.unlock() }
        for copy in bookmarkCopies(stem(fileName) + ".") { try? FileManager.default.removeItem(at: copy) }
    }

    private func bookmarkCopies(_ prefix: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) && Int(stampOf($0, after: prefix)) != nil }
            .sorted { Int(stampOf($0, after: prefix)) ?? 0 > Int(stampOf($1, after: prefix)) ?? 0 }
    }

    /// The kept file's name a file set aside for not reading was, or nil.
    private func unreadable(_ name: String) -> String? {
        guard let range = name.range(of: ".unreadable-") else { return nil }
        let was = String(name[..<range.lowerBound]) + ".json"
        return Self.keeps(was) ? was : nil
    }

    /// A profile deleted: every copy of its spaces' session files, and of
    /// the files every profile shares (they list its spaces, pins and
    /// windows), wherever they are kept.
    func forget(spaces: [UUID]) {
        lock.lock()
        defer { lock.unlock() }
        let ids = spaces.map(\.uuidString)
        let shared = ["spaces", "pins", "pin-folders", "windows", "profiles"]
        let files = FileManager.default
        guard let walk = files.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for case let url as URL in walk {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else { continue }
            let name = url.lastPathComponent
            let base = name.split(separator: ".").first.map(String.init) ?? name
            if ids.contains(where: name.contains) || shared.contains(base) { try? files.removeItem(at: url) }
        }
        for name in (try? files.contentsOfDirectory(atPath: root.path)) ?? [] {
            guard let was = unreadable(name), ids.contains(where: was.contains) || shared.contains(stem(was)) else { continue }
            try? files.removeItem(at: root.appendingPathComponent(name))
        }
    }

    /// What you deleted yourself, gone once it is a week old.
    func expire(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        expireDeleted(now: now)
    }

    private func expireDeleted(now: Date) {
        let deleted = folder.appendingPathComponent("deleted", isDirectory: true)
        for url in (try? FileManager.default.contentsOfDirectory(at: deleted, includingPropertiesForKeys: nil)) ?? []
        where now.timeIntervalSince(modified(url)) > Self.deletedFor {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Every kept copy of a file, newest first: the ones kept before it
    /// shrank, then by day.
    private func copies(of name: String) -> [URL] {
        let files = FileManager.default
        let shrunk = (try? files.contentsOfDirectory(at: folder.appendingPathComponent("shrunk"), includingPropertiesForKeys: nil)) ?? []
        let prefix = stem(name) + "."
        let before = shrunk.filter { $0.lastPathComponent.hasPrefix(prefix) && Int(stampOf($0, after: prefix)) != nil }
            .sorted { stampOf($0, after: prefix) > stampOf($1, after: prefix) }
        let byDay = dayFolders().reversed().map { $0.appendingPathComponent(name) }
            .filter { files.fileExists(atPath: $0.path) }
        // The latest first, then newest first across the rest: a shrunk
        // copy is stamped, a day's copy is that day's.
        let latest = [folder.appendingPathComponent("latest").appendingPathComponent(name)]
            .filter { files.fileExists(atPath: $0.path) }
        return latest + (before + byDay).sorted { modified($0) > modified($1) }
    }

    // MARK: -

    private func keep(_ file: URL, as copy: URL) {
        try? FileManager.default.removeItem(at: copy)
        try? FileManager.default.copyItem(at: file, to: copy)
    }

    private func dayFolders() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.count == 10 && $0.lastPathComponent.first?.isNumber == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func prune() {
        let all = dayFolders()
        for old in all.dropLast(Self.days) { try? FileManager.default.removeItem(at: old) }
        expireDeleted(now: Date())
    }

    private func trim(_ folder: URL) {
        let all = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { modified($0) > modified($1) }
        for old in all.dropFirst(Self.most) { try? FileManager.default.removeItem(at: old) }
    }

    private func modified(_ url: URL) -> Date {
        // A copy keeps its file's dates: a stamped copy is ordered by its
        // stamp, and a day's by the start of its day, as it holds what the
        // file was before that day's first write.
        let name = url.lastPathComponent
        if let dot = name.dropLast(5).lastIndex(of: "."), let stamp = Double(name[name.index(after: dot)...].dropLast(5)) {
            return Date(timeIntervalSince1970: stamp / 1000)
        }
        let day = url.deletingLastPathComponent().lastPathComponent
        let parts = day.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3, let date = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) {
            return date
        }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? .distantPast
    }

    private func stem(_ name: String) -> String {
        name.hasSuffix(".json") ? String(name.dropLast(5)) : name
    }

    private func stampOf(_ url: URL, after prefix: String) -> String {
        String(url.lastPathComponent.dropFirst(prefix.count).dropLast(5))
    }

    /// Milliseconds: two copies of one file in a second each keep a name.
    private func stamp() -> String { String(Int(Date().timeIntervalSince1970 * 1000)) }

    private func today() -> String { Self.day(of: Date()) }

    /// A day folder's name: 2026-11-30.
    static func day(of date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
