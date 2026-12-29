import XCTest
@testable import Search

final class FreshWindowsTests: XCTestCase {
    private func space(_ profile: UUID) -> Space {
        Space(id: UUID(), name: "Fixture", colour: 1, profile: profile)
    }

    func testLaterWindowKeepsItsFileOwnerAndTheOwnersMergeInFileOrder() {
        let a = space(UUID()), b = space(UUID()), c = space(UUID())
        let group = UUID()
        let first = WindowRecord()
        var ownerB = WindowRecord(space: b.id)
        ownerB.merge = group
        var ownerC = WindowRecord(space: c.id)
        ownerC.merge = group
        var named = WindowRecord(space: c.id)
        let entry = Session.Entry(url: "https://example.test", title: "", name: "Saved")
        named.rows = [c.id.uuidString: Session.Shape(tabs: [entry], active: 0)]
        let empty = WindowRecord(space: a.id)
        let input = [first, ownerB, empty, ownerC, named]
        let together = FreshWindows.retained(input, spaces: [a, b, c], sessions: [:], merging: true)
        XCTAssertEqual(together.map(\.id), [first.id, ownerB.id, ownerC.id, named.id])
        XCTAssertEqual(together.last?.rows[c.id.uuidString]?.active, -1)
        let separate = FreshWindows.retained(input, spaces: [a, b, c], sessions: [:], merging: false)
        XCTAssertEqual(separate.map(\.id), [first.id, ownerC.id, named.id])
    }

    func testAnEmptyFileOutranksItsOldWindowRowAndDiscardedTwinsStayGone() {
        let b = space(UUID())
        let twin = UUID()
        let first = WindowRecord()
        var owner = WindowRecord(space: b.id)
        var later = WindowRecord(space: b.id)
        let obsolete = Session.Entry(url: "https://old.test", title: "", name: "Old", twinID: twin)
        let keep = Session.Entry(url: "https://new.test", title: "", name: "Stay")
        owner.rows[b.id.uuidString] = .init(tabs: [obsolete], active: 0)
        later.rows[b.id.uuidString] = .init(tabs: [obsolete, keep], active: 1)
        let files = [b.id: Session.FreshRow(hasUnpinnedTabs: false, discardedTwins: [twin])]
        let result = FreshWindows.retained([first, owner, later], spaces: [b], sessions: files, merging: true)
        XCTAssertEqual(result.map(\.id), [first.id, owner.id, later.id])
        XCTAssertTrue(result.first(where: { $0.id == owner.id })?.rows.isEmpty == true)
        XCTAssertEqual(result.last?.rows[b.id.uuidString]?.tabs.map(\.url), [keep.url])
    }

    func testNoWindowsAndOnlyOneWindow() {
        XCTAssertTrue(FreshWindows.retained([], spaces: [], sessions: [:], merging: false).isEmpty)
        let first = WindowRecord()
        let result = FreshWindows.retained([first], spaces: [], sessions: [:], merging: true)
        XCTAssertEqual(result.map(\.id), [first.id])
    }
}
