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

    func testTwoApplicationsCannotDiscoverEachOthersProfilesOrReadCounts() throws {
        let first = isolatedImportLocations()
        let other = isolatedImportLocations()
        for path in ["Google/Chrome/Default/Bookmarks", "Firefox/Profiles/a/places.sqlite", "Orion/Defaults/favourites.plist"] {
            let file = first.support.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        let found = ImportSource.installed(in: first)
        XCTAssertEqual(Set(found.map(\.name)), ["Chrome", "Firefox", "Orion"])
        XCTAssertTrue(ImportSource.installed(in: other).isEmpty)
        let counter = try XCTUnwrap(first.requests)
        XCTAssertEqual(counter.count, 0)
        counter.record()
        XCTAssertEqual(other.requests?.count, 0)
        XCTAssertEqual(counter.count, 1)
    }
}
