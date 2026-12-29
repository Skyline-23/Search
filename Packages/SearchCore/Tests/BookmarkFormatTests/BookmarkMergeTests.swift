import BookmarkFormat
import Foundation
import XCTest

final class BookmarkMergeTests: XCTestCase {
    private func link(_ page: String) -> BookmarkNode {
        BookmarkNode(title: page, url: "https://example.test/\(page)", children: nil)
    }

    func testReplacementFollowsMovedIDsAndPreservesNewChildrenInAnImportedFolder() throws {
        let kept = link("manual"), old = link("old"), other = link("outside")
        let folder = BookmarkNode.folder("Imported", [kept])
        let foreign = BookmarkNode.folder("Other", [old, other])
        let result = try BookmarkMerge(existing: [folder, foreign], incoming: [], from: "Desk",
                                   top: "Desk", replacing: [old.id, folder.id], trackingIDs: true)
        XCTAssertEqual(result.roots.first, folder)
        XCTAssertEqual(result.roots.last?.children, [other])
        XCTAssertEqual(result.kept, Set([kept.url!, other.url!]))
        XCTAssertTrue(result.ids.isEmpty)
        XCTAssertFalse(result.becameTop)
    }

    func testFirstFolderWinsAndOnlyLocalDuplicatesAreSkipped() throws {
        let original = link("old"), copy = link("old"), fresh = link("new")
        let first = BookmarkNode.folder("one", [original])
        let last = BookmarkNode.folder("one", [])
        let same = BookmarkNode.folder("one", [copy, fresh])
        let atRoot = link("old")
        let result = try BookmarkMerge(existing: [first, last], incoming: [same, atRoot], from: "Desk",
                                   top: "Desk", trackingIDs: true)
        XCTAssertEqual(result.added, 2)
        XCTAssertEqual(result.already, 1)
        XCTAssertEqual(result.ids, [fresh.id, atRoot.id])
        XCTAssertEqual(result.roots.first?.children, [original, fresh])
        XCTAssertEqual(result.roots[1], last)
        XCTAssertEqual(result.kept.count, 2)
    }

    func testHalfAlreadyPresentRecoversTheOldTopLevelRuleForFilesAndDirectImports() throws {
        let a = link("old"), b = link("new")
        for track in [true, false] {
            let result = try BookmarkMerge(existing: [a], incoming: [a, b], from: "A", top: nil, trackingIDs: track)
            XCTAssertTrue(result.becameTop)
            XCTAssertEqual(result.roots, [a, b])
            XCTAssertEqual(result.ids, track ? [b.id] : [])
        }
    }

    func testOnlyDirectImportsTrackNewFolderIDs() throws {
        let folder = BookmarkNode.folder("nested", [link("a"), link("b")])
        let result = try BookmarkMerge(existing: [link("keep")], incoming: [folder], from: "Desk",
                                   top: "Other", trackingIDs: true)
        let ids = [folder.id] + folder.children!.map(\.id) + [result.roots[1].id]
        XCTAssertEqual(result.ids, ids)
        XCTAssertEqual(result.added, 2)
    }

    func testLargeTreeChecksCancellationBeforePublishing() {
        let incoming = (0..<1_000).map { link(String($0)) }
        var checks = 0
        XCTAssertThrowsError(try BookmarkMerge(existing: [], incoming: incoming, from: "Desk",
                                               top: nil, trackingIDs: true) {
            checks += 1
            if checks == 3 { throw CancellationError() }
        })
        XCTAssertEqual(checks, 3)
    }
}
