import Foundation
import XCTest
@testable import Search

final class SpaceLayoutTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testRepairKeepsOnlyOnePersonalHomeAndPreservesDeliberateOrder() {
        let profile = UUID()
        var mistaken = Space.first()
        mistaken.profile = profile
        let second = Space(id: UUID(), name: "Later", colour: 0)
        let input = [second, mistaken, Space.first()]
        for marked in [true, false] {
            let layout = SpaceLayout(saved: input, profiles: [.personal], moved: marked)
            XCTAssertEqual(layout.all, [second, Space.first()])
            XCTAssertEqual(layout.spaces(for: Profile.personalID), layout.all)
            XCTAssertEqual(layout.spaces(for: profile), [])
        }
    }

    func testRemovingTheFirstSpaceDoesNotRecreateItWhenPersonalHasAReplacement() {
        let kept = Space(id: UUID(), name: "Home", colour: 1)
        var personal = Profile.personal
        personal.home = kept.id
        for moved in [true, false] {
            XCTAssertEqual(SpaceLayout(saved: [kept], profiles: [personal], moved: moved).all, [kept])
            XCTAssertEqual(SpaceLayout(saved: [kept], profiles: [.personal], moved: moved).all,
                           [Space.first(), kept])
            XCTAssertEqual(SpaceLayout(saved: [], profiles: [personal], moved: moved).all, [Space.first()])
        }
    }

    func testCachedAndDirectRowsMatchAcrossInterleavedProfilesAndLegacyFiles() {
        let id = UUID()
        let home = Space(id: UUID(), name: "Home", colour: 1, profile: id)
        let extra = Space(id: UUID(), name: "Extra", colour: 2, profile: id)
        let local = Space(id: UUID(), name: "Local", colour: 3)
        let profile = Profile(id: id, name: "Work", home: home.id)
        let inputs: [[Space]] = [[home, .first(), extra, local], [extra, local, home, .first()],
                                 [home, extra, home, .first()], [local, extra], [], [.first(), .first()]]
        for input in inputs {
            for marked in [false, true] {
                let layout = SpaceLayout(saved: input, profiles: [.personal, profile], moved: marked)
                let rows = layout.rows()
                for owner in [Profile.personalID, id, UUID()] {
                    XCTAssertEqual(rows[owner] ?? [], layout.spaces(for: owner))
                    XCTAssertTrue(layout.spaces(for: owner).allSatisfy { $0.profileID == owner })
                }
            }
        }
        XCTAssertEqual(SpaceLayout(saved: inputs[0], profiles: [.personal, profile], moved: false).all,
                       [.first(), home, extra, local])
        XCTAssertEqual(SpaceLayout(saved: inputs[0], profiles: [.personal, profile], moved: true).all, inputs[0])
    }

    @MainActor
    func testEachProfileSharesOneReadAndInvalidationReloadsTheNextSnapshot() {
        let other = UUID()
        let second = Space(id: UUID(), name: "Work", colour: 1, profile: other)
        final class Source: SpaceReading {
            var saved = [Space]()
            var count = 0
            func loadLayout() -> SpaceLayout {
                count += 1
                return SpaceLayout(saved: saved, profiles: [.personal], moved: false)
            }
        }
        let source = Source()
        source.saved = [.first(), second]
        let row = SpaceRows(storage: source)
        XCTAssertEqual(row.spaces(for: other), [second])
        XCTAssertEqual(row.spaces(for: Profile.personalID), [.first()])
        XCTAssertEqual(row.spaces(for: UUID()), [])
        XCTAssertEqual(source.count, 1)
        source.saved = [.first()]
        XCTAssertNil(row.fresh()[other])
        XCTAssertEqual(row.spaces(for: other), [second])
        row.invalidate()
        XCTAssertEqual(row.spaces(for: other), [])
        XCTAssertEqual(source.count, 3)
    }
}
