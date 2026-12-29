import XCTest
@testable import Search

@MainActor
final class PinLibraryTests: XCTestCase {
    private func pin(_ title: String) -> PinDef {
        PinDef(id: UUID(), letter: "P", home: "https://example.test/", title: title)
    }

    func testIndependentWindowsSeeOnlyTheirOwnApplicationsChanges() {
        let first = PinLibrary.isolated, second = PinLibrary.isolated
        let space = UUID(), profile = UUID()
        let local = pin("Here"), shared = pin("Everywhere")
        let updates = expectation(description: "One space and one shared change")
        updates.expectedFulfillmentCount = 2
        let observer = first.changes.addObserver(forName: Pins.changed, object: nil, queue: nil) { _ in updates.fulfill() }
        let other = second.changes.addObserver(forName: Pins.changed, object: nil, queue: nil) { _ in
            XCTFail("This update belongs to the first app")
        }
        defer { first.changes.removeObserver(observer); second.changes.removeObserver(other) }

        first.adopt([space: [local]], in: [space], shared: [shared], profile: profile)
        first.adopt([space: [local]], in: [space], shared: [shared], profile: profile)
        wait(for: [updates], timeout: 0.2)
        XCTAssertEqual(first.defs(space), [local])
        XCTAssertEqual(first.shared(profile), [shared])
        XCTAssertTrue(second.defs(space).isEmpty)
        XCTAssertTrue(second.shared(profile).isEmpty)
    }

    func testDeletingBeforeFirstReadKeepsEveryOtherSpaceAndSharedProfile() throws {
        let removed = UUID(), kept = UUID(), profile = UUID(), other = UUID()
        let local = pin("Room"), shared = pin("Across"), elsewhere = pin("Other Profile")
        let folder = PinFolder(id: UUID(), name: "Folder")
        let data = try XCTUnwrap(Pins.encode(bySpace: [removed: [local], kept: [local]], shared: [shared],
                                              others: [profile: [shared], other: [elsewhere]]))
        let files = TestPinFiles()
        files.archive = try XCTUnwrap(Pins.archive(data))
        files.folders = [removed: [folder], kept: [folder]]
        let store = PinLibrary(files: files, changes: NotificationCenter())
        store.forget(removed)
        XCTAssertEqual(files.archive?.bySpace, [kept: [local]])
        XCTAssertEqual(files.folders, [kept: [folder]])
        XCTAssertEqual(files.archive?.shared[profile], [shared])
        store.forgetShared(of: profile)
        XCTAssertEqual(files.reads, 1)
        let reopened = PinLibrary(files: files, changes: NotificationCenter())
        XCTAssertEqual(reopened.defs(kept), [local])
        XCTAssertTrue(reopened.defs(removed).isEmpty)
        XCTAssertEqual(reopened.shared(Profile.personalID), [shared])
        XCTAssertEqual(reopened.shared(other), [elsewhere])
        XCTAssertTrue(reopened.shared(profile).isEmpty)
        XCTAssertEqual(files.reads, 2)
        XCTAssertEqual(files.migrations, 0)
    }

    func testOnlyMissingPinsMigrateFromSessionsAndFolderReadsStayLazy() {
        let space = UUID()
        let existing = pin("Before")
        let files = TestPinFiles()
        files.archive = nil
        files.oldPins = [space: [existing]]
        let store = PinLibrary(files: files, changes: NotificationCenter())
        XCTAssertEqual(store.defs(space), [existing])
        XCTAssertEqual(store.defs(space), [existing])
        XCTAssertEqual(files.migrations, 1)
        XCTAssertEqual(files.writes, 1)
        XCTAssertEqual(files.folderReads, 0)
        XCTAssertTrue(store.folders(space).isEmpty)
        XCTAssertTrue(store.folders(space).isEmpty)
        XCTAssertEqual(files.folderReads, 1)
    }
}
