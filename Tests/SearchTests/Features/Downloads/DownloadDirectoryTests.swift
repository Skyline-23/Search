import Foundation
import XCTest
@testable import Search

extension DownloadDirectory {
    static func transient() -> DownloadDirectory {
        let base = TestWorld.home.appendingPathComponent(UUID().uuidString)
        return DownloadDirectory(file: { base.appendingPathComponent($0.uuidString + ".json") })
    }
}

@MainActor
final class DownloadDirectoryTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testRetainedDownloadListCannotRecreateADeletedProfilesFile() throws {
        let id = UUID()
        let file = Store.file("downloads-\(id.uuidString).json")
        guard Store.testing, file.path.hasPrefix(TestWorld.home.path + "/") else { return XCTFail("Test world required") }
        let active = Shared.fetches.lists.list(for: id)
        let item = Keep(name: "local.zip", from: "example.test", path: "/fixture/local.zip",
                        date: Date(), address: "https://example.test/local.zip")
        active.add(item)
        Disk.drain()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        Shared.fetches.retire(profile: id)
        Disk.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        active.add(item)
        Disk.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(active.persists)
        XCTAssertTrue(Shared.fetches.lists.list(for: Profile.personalID).persists)
    }

    func testTwoRegistriesDoNotRetireEachOthersListsOrRetainLateArrivals() {
        let one = Fetches(lists: .transient())
        let two = Fetches(lists: .transient())
        let id = UUID()
        let first = one.lists.list(for: id)
        let second = two.lists.list(for: id)
        let personal = one.lists.list(for: Profile.personalID)
        XCTAssertFalse(first === second)
        one.retire(profile: id)
        XCTAssertFalse(first.persists)
        XCTAssertTrue(second.persists)
        XCTAssertTrue(second === two.lists.list(for: id))
        weak var late: Loot?
        do {
            let receipt = one.lists.list(for: id)
            late = receipt
            XCTAssertFalse(receipt.persists)
            XCTAssertTrue(receipt === one.lists.list(for: id))
        }
        XCTAssertNil(late)
        one.retire(profile: Profile.personalID)
        XCTAssertTrue(personal.persists)
        XCTAssertTrue(personal === one.lists.list(for: Profile.personalID))
    }
}
