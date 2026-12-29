import Foundation
import XCTest
@testable import Search

extension XCTestCase {
    func isolatedImportLocations() -> ImportLocations {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return ImportLocations(fixtures: base)
    }
}

final class ImportLocationTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testTwoApplicationsCannotDiscoverEachOthersProfilesOrReadCounts() async throws {
        let first = isolatedImportLocations()
        let other = isolatedImportLocations()
        for path in ["Google/Chrome/Default/Bookmarks", "Firefox/Profiles/a/places.sqlite", "Orion/Defaults/favourites.plist"] {
            let file = first.support.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        let found = await BrowserImports(locations: first).discover().sources
        XCTAssertEqual(Set(found.map(\.name)), ["Chrome", "Firefox", "Orion"])
        let separate = await BrowserImports(locations: other).discover()
        XCTAssertTrue(separate.sources.isEmpty)
        let counter = try XCTUnwrap(first.requests)
        XCTAssertEqual(counter.count, 0)
        counter.record()
        XCTAssertEqual(other.requests?.count, 0)
        XCTAssertEqual(counter.count, 1)
    }

    func testSeparateImportSessionsDoNotReuseEachOthersAuthorization() async throws {
        let files = isolatedImportLocations()
        let root = files.support.appendingPathComponent("Google/Chrome", isDirectory: true)
        let profile = root.appendingPathComponent("Default", isDirectory: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try Data().write(to: profile.appendingPathComponent("Bookmarks"))
        let fixture = root.appendingPathComponent("Safe Storage")
        try "synthetic".write(to: fixture, atomically: true, encoding: .utf8)

        func chrome(_ session: BrowserImports) async throws -> Chromium.Source {
            let list = await session.discover()
            guard case .chromium(let found) = try XCTUnwrap(list.sources.first) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return found
        }

        let first = BrowserImports(locations: files)
        let second = BrowserImports(locations: files)
        let requests = try XCTUnwrap(files.requests)
        let original = try await chrome(first)
        XCTAssertNotNil(Chromium.storageKey(original))
        try FileManager.default.removeItem(at: fixture)
        let again = try await chrome(first)
        XCTAssertNotNil(Chromium.storageKey(again))
        XCTAssertEqual(requests.count, 1)
        let other = try await chrome(second)
        XCTAssertTrue(Chromium.storageKey(other) == nil)
        XCTAssertEqual(requests.count, 2)
    }

    func testSelectingAnotherFolderOnlyAffectsTheNextReadInThisSession() async throws {
        let files = isolatedImportLocations()
        // Exercise the normal picker policy against two synthetic trees.
        let roots = ImportLocations(support: files.support, safari: files.safari, applications: [])
        let first = BrowserImports(locations: roots)
        let second = BrowserImports(locations: roots)
        let source = try XCTUnwrap(Chromium.known(in: roots).first { $0.name == "Chrome" })
        func folder(_ name: String) throws -> URL {
            let root = files.support.appendingPathComponent(name, isDirectory: true)
            let dir = root.appendingPathComponent("Default", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: dir.appendingPathComponent("Bookmarks"))
            return root.resolvingSymlinksInPath()
        }

        let a = try folder("A")
        let b = try folder("B")
        let chosen = await first.choose(a, for: source)
        XCTAssertTrue(chosen)
        let original = await first.discover()
        guard case .chromium(let captured) = try XCTUnwrap(original.sources.first) else { return XCTFail("No profile") }
        let switched = await first.choose(b, for: source)
        XCTAssertTrue(switched)
        let missing = await first.choose(files.support.appendingPathComponent("missing"), for: source)
        XCTAssertFalse(missing)
        let next = await first.discover()
        guard case .chromium(let current) = try XCTUnwrap(next.sources.first) else { return XCTFail("No profile") }
        XCTAssertEqual(captured.root, a)
        XCTAssertEqual(current.root, b)
        XCTAssertEqual(next.profiles[ImportSource.chromium(current).id]?.map(\.id), ["Default"])
        let untouched = await second.discover()
        XCTAssertTrue(untouched.sources.isEmpty)
    }
}
