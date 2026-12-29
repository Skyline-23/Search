import Foundation
import os

/// The support and Safari roots belong to the application opening the sheet.
/// Probe runs only inspect files under their own root. The counter records
/// whether an import asked for a key, never what it read.
struct ImportLocations: Sendable, Hashable {
    let support: URL
    let safari: URL
    let applications: [URL]
    let requests: ImportRequests?

    init(support: URL, safari: URL, applications: [URL]) {
        self.support = support
        self.safari = safari
        self.applications = applications
        requests = nil
    }

    init(fixtures: URL) {
        support = fixtures
        safari = fixtures.appendingPathComponent("Safari", isDirectory: true)
        applications = []
        requests = ImportRequests()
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
