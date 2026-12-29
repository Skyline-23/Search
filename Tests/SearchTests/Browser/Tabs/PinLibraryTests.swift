import XCTest
@testable import Search

extension PinLibrary {
    /// Each registry owns its pins, folder order and delivery of changes.
    static var isolated: PinLibrary {
        PinLibrary(files: PinFiles(read: { .init() }, write: { _ in }, legacy: { [:] },
                                   readFolders: { [:] }, writeFolders: { _ in }),
                   changes: NotificationCenter())
    }
}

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
        var archive = try XCTUnwrap(Pins.archive(data))
        var folders = [removed: [folder], kept: [folder]]
        var reads = 0
        let files = PinFiles(read: { reads += 1; return archive }, write: { archive = $0 },
                             legacy: { XCTFail("This file is readable"); return [:] },
                             readFolders: { folders }, writeFolders: { folders = $0 })
        let store = PinLibrary(files: files, changes: NotificationCenter())
        store.forget(removed)
        XCTAssertEqual(archive.bySpace, [kept: [local]])
        XCTAssertEqual(folders, [kept: [folder]])
        XCTAssertEqual(archive.shared[profile], [shared])
        store.forgetShared(of: profile)
        XCTAssertEqual(reads, 1)
        let reopened = PinLibrary(files: files, changes: NotificationCenter())
        XCTAssertEqual(reopened.defs(kept), [local])
        XCTAssertTrue(reopened.defs(removed).isEmpty)
        XCTAssertEqual(reopened.shared(Profile.personalID), [shared])
        XCTAssertEqual(reopened.shared(other), [elsewhere])
        XCTAssertTrue(reopened.shared(profile).isEmpty)
        XCTAssertEqual(reads, 2)
    }

    func testOnlyMissingPinsMigrateFromSessionsAndFolderReadsStayLazy() {
        let space = UUID()
        let existing = pin("Before")
        var migrations = 0, folderReads = 0, writes = 0
        let files = PinFiles(read: { nil }, write: { _ in writes += 1 },
                             legacy: { migrations += 1; return [space: [existing]] },
                             readFolders: { folderReads += 1; return [:] }, writeFolders: { _ in })
        let store = PinLibrary(files: files, changes: NotificationCenter())
        XCTAssertEqual(store.defs(space), [existing])
        XCTAssertEqual(store.defs(space), [existing])
        XCTAssertEqual(migrations, 1)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(folderReads, 0)
        XCTAssertTrue(store.folders(space).isEmpty)
        XCTAssertTrue(store.folders(space).isEmpty)
        XCTAssertEqual(folderReads, 1)
    }
}
