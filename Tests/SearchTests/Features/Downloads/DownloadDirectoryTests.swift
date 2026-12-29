import Foundation
import XCTest
@testable import Search

extension DownloadDirectory {
    static func transient() -> DownloadDirectory {
        let base = TestWorld.home.appendingPathComponent(UUID().uuidString)
        return DownloadDirectory(folder: base, writer: FileWriter(backups: nil))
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
        let folder = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("downloads-\(id.uuidString).json")
        let writer = FileWriter(backups: nil)
        let fetches = Fetches(lists: DownloadDirectory(folder: folder, writer: writer), picker: TestDownloadPicker(), processes: .isolated())
        let active = fetches.lists.list(for: id)
        let item = Keep(name: "local.zip", from: "example.test", path: "/fixture/local.zip",
                        date: Date(), address: "https://example.test/local.zip")
        active.add(item)
        writer.drain()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        fetches.retire(profile: id)
        writer.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        active.add(item)
        writer.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(active.persists)
        XCTAssertTrue(fetches.lists.list(for: Profile.personalID).persists)
    }

    func testASecondRegistryDoesNotInheritAPanelOrItsAnswer() throws {
        let first = isolatedWindows(), second = isolatedWindows()
        let a = try XCTUnwrap(first.fetches.picker as? TestDownloadPicker)
        let b = try XCTUnwrap(second.fetches.picker as? TestDownloadPicker)
        a.answer = .folder(TestWorld.home)
        let whileOpen = a.presented.sink { name in
            XCTAssertNil(b.pick(name, in: TestWorld.home))
        }
        defer { whileOpen.cancel() }
        XCTAssertEqual(a.pick("a.pdf", in: TestWorld.home), TestWorld.home.appendingPathComponent("a.pdf"))
        XCTAssertEqual(a.requests, ["a.pdf"])
        XCTAssertEqual(b.requests, ["a.pdf"])
        XCTAssertNil(b.pick("b.pdf", in: TestWorld.home))
        XCTAssertEqual(a.requests, ["a.pdf"])
    }

    func testTwoRegistriesDoNotRetireEachOthersListsOrRetainLateArrivals() {
        let one = Fetches(lists: .transient(), picker: TestDownloadPicker(), processes: .isolated())
        let two = Fetches(lists: .transient(), picker: TestDownloadPicker(), processes: .isolated())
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
