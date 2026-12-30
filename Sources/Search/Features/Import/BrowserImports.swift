import Foundation
import os

/// The support and Safari roots belong to the application opening the sheet.
/// Probe runs only inspect files under their own root. The counter records
/// whether an import asked for a key, never what it read.
struct ImportLocations: Sendable, Hashable {
    let support: URL
    let safari: URL
    let applications: [URL]
    enum Access: Hashable, Sendable {
        case local
        case fixtures(ImportRequests)
    }
    let access: Access

    var isFixture: Bool {
        if case .fixtures = access { return true }
        return false
    }

    var requests: ImportRequests? {
        if case .fixtures(let counter) = access { return counter }
        return nil
    }

    init(support: URL, safari: URL, applications: [URL]) {
        self.support = support
        self.safari = safari
        self.applications = applications
        access = .local
    }

    init(fixtures: URL) {
        support = fixtures
        safari = fixtures.appendingPathComponent("Safari", isDirectory: true)
        applications = []
        access = .fixtures(ImportRequests())
    }

    var arc: URL { support.appendingPathComponent("Arc/StorableSidebar.json") }
}

final class ImportRequests: Sendable, Hashable {
    private let reads = OSAllocatedUnfairLock(initialState: 0)
    var count: Int { reads.withLock { $0 } }
    func record() { reads.withLock { $0 += 1 } }

    static func == (a: ImportRequests, b: ImportRequests) -> Bool { a === b }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// A chosen folder lives for one application session (#415). Resolve it
/// before publishing a source so an import already underway keeps its own
/// root when another window makes a different choice.
actor BrowserImports {
    nonisolated let locations: ImportLocations
    private lazy var chromium = Chromium.known(in: locations)
    private var selected = [String: URL]()

    init(locations: ImportLocations) {
        self.locations = locations
    }

    func choose(_ folder: URL, for source: Chromium.Source) -> Bool {
        guard case .local = locations.access, source.locations == locations else { return false }
        let candidate = folder.resolvingSymlinksInPath()
        var checked = source
        checked.rootOverride = candidate
        guard !checked.profiles.isEmpty, !Task.isCancelled else { return false }
        selected[source.name] = candidate
        return true
    }

    func arcAvailable() -> Bool { FileManager.default.fileExists(atPath: locations.arc.path) }

    func discover() -> ImportCatalog {
        var result = ImportCatalog()
        for var source in chromium {
            if Task.isCancelled { return result }
            source.rootOverride = selected[source.name]
            let discovery = source.discovery
            if !discovery.profiles.isEmpty { result.add(source, folders: discovery.profiles) }
            if discovery.profiles.isEmpty || discovery.error != nil, source.appInstalled {
                result.unreadable.append(.init(source: source, error: discovery.error, partial: !discovery.profiles.isEmpty))
            }
        }
        for source in Mozilla.known(in: locations) {
            if Task.isCancelled { return result }
            let paths = source.files
            if !paths.isEmpty { result.add(source, files: paths) }
        }
        var readSafari = false
        for source in WebKitBrowser.known(in: locations) {
            if Task.isCancelled { return result }
            let folders = source.profiles
            guard !folders.isEmpty else { continue }
            if source.kind == .safari { readSafari = true }
            result.add(source, folders: folders)
        }
        // Safari as an export source only when its own files did not open.
        result.safari = !readSafari && locations.applications.contains {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("Safari.app").path)
        }
        return result
    }

    func count(_ source: ImportSource, profile: String?) -> Counts {
        Counts(preview: source.preview(profile: profile), spaces: source.arcCounts(profile: profile))
    }

    struct Counts: Sendable {
        let preview: ImportSource.Preview
        let spaces: (spaces: Int, pinned: Int)?
    }

    func sidebar(_ source: ImportSource, profile: String?) -> ArcSidebar? {
        source.arcSidebar(profile: profile)
    }
}

struct ImportCatalog: Sendable {
    private(set) var sources = [ImportSource]()
    private(set) var profiles = [String: [ImportSource.Profile]]()
    private(set) var usual = [String: String]()
    var unreadable = [Chromium.Unavailable]()
    var safari = false

    /// One listing per source per discovery. The profile names and the
    /// selected profile must describe the same folders and metadata.
    /// Actual imports still check the chosen source again before reading.
    fileprivate mutating func add(_ source: Chromium.Source, folders: [URL]) {
        let browser = ImportSource.chromium(source)
        let state = source.localState
        let names = browser.sidebarProfileNames.merging(state.names) { own, _ in own }
        let visible = folders.filter { !["Guest Profile", "System Profile"].contains($0.lastPathComponent) }
        let ids = visible.map(\.lastPathComponent).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let root = source.root.lastPathComponent
        let list = ids.map { ImportSource.Profile(id: $0, name: names[$0] ?? ($0 == root ? source.name : $0)) }
        let available = Set(ids)
        let chosen = state.last.first(where: available.contains) ?? Self.recent(visible)
        add(browser, profiles: list, usual: chosen)
    }

    /// Read each candidate's dates at most once. Preserve directory order
    /// on ties, including profiles with no dated data files.
    private static func recent(_ folders: [URL]) -> String? {
        guard folders.count > 1 else { return folders.first?.lastPathComponent }
        var latest: (id: String, time: Date)?
        for folder in folders {
            let time = ["History", "Bookmarks", "Login Data"].compactMap {
                (try? folder.appendingPathComponent($0).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }.max() ?? .distantPast
            if let latest, latest.time >= time { continue }
            latest = (folder.lastPathComponent, time)
        }
        return latest?.id
    }

    fileprivate mutating func add(_ source: Mozilla.Source, files: [URL]) {
        let info = source.ini
        var seen = Set<String>()
        let list = files.map { $0.deletingLastPathComponent().lastPathComponent }
            .filter { seen.insert($0).inserted }
            .map { ImportSource.Profile(id: $0, name: info.names[$0] ?? $0) }
        let chosen = info.usual.flatMap { seen.contains($0) ? $0 : nil } ?? list.first?.id
        add(.mozilla(source), profiles: list, usual: chosen)
    }

    fileprivate mutating func add(_ source: WebKitBrowser.Source, folders: [URL]) {
        let names = source.names
        let list = folders.map(\.lastPathComponent)
            .map { ImportSource.Profile(id: $0, name: names[$0] ?? ($0 == "Defaults" ? "Default" : $0)) }
        add(.webkit(source), profiles: list, usual: list.first?.id)
    }

    private mutating func add(_ source: ImportSource, profiles list: [ImportSource.Profile], usual preferred: String?) {
        sources.append(source)
        profiles[source.id] = list
        usual[source.id] = preferred
    }
}
