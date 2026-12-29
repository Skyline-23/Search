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
            if !discovery.profiles.isEmpty { result.add(.chromium(source)) }
            if discovery.profiles.isEmpty || discovery.error != nil, source.appInstalled {
                result.unreadable.append(.init(source: source, error: discovery.error, partial: !discovery.profiles.isEmpty))
            }
        }
        if Task.isCancelled { return result }
        for source in Mozilla.installed(in: locations) { result.add(.mozilla(source)) }
        let web = WebKitBrowser.installed(in: locations)
        for source in web { result.add(.webkit(source)) }
        // Safari as an export source only when its own files did not open.
        result.safari = !web.contains { $0.kind == .safari } &&
            FileManager.default.fileExists(atPath: "/Applications/Safari.app")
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

    fileprivate mutating func add(_ source: ImportSource) {
        let list = source.profiles
        sources.append(source)
        profiles[source.id] = list
        usual[source.id] = source.usual(in: list)
    }
}
