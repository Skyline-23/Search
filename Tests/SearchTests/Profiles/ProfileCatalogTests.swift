import Foundation
import XCTest
@testable import Search

@MainActor
final class ProfileCatalogTests: XCTestCase {
    func testCreatingAndRemovingAProfileBracketItsHomeAndCleanup() {
        var steps = [String]()
        var saved = [Profile]()
        var homes = [Space]()
        let profiles = Profiles(initial: [.personal], persist: {
            steps.append("save")
            saved = $0
        }, insertHome: { home in
            XCTAssertEqual(saved.last?.home, home.id)
            XCTAssertEqual(saved.last?.id, home.profile)
            homes.append(home)
            steps.append("home")
        }, erase: { id in
            XCTAssertEqual(saved.last?.id, id)
            steps.append("cleanup")
        })
        let work = profiles.add(named: "A", home: Space(id: UUID(), name: "Start", colour: 3))
        XCTAssertEqual(homes.first?.sharesSignIns, true)
        profiles.delete(Profile.personalID)
        profiles.delete(UUID())
        profiles.delete(work.id)
        profiles.delete(work.id)
        XCTAssertEqual(saved, [.personal])
        XCTAssertEqual(steps, ["save", "home", "cleanup", "save"])
    }

    func testUnrelatedCataloguesCanShareAnIdentifierWithoutSharingWrites() {
        let other = Profile(id: UUID(), name: "Lab", home: UUID())
        let list: [Profile] = [.personal, other]
        var changes = [[Profile]]()
        let left = Profiles(initial: list, persist: { changes.append($0) },
                            insertHome: { _ in XCTFail() }, erase: { _ in XCTFail() })
        let right = Profiles(initial: list, persist: { _ in XCTFail() },
                             insertHome: { _ in XCTFail() }, erase: { _ in XCTFail() })
        left.rename(other.id, to: "  ")
        left.rename(other.id, to: "  Work  ")
        left.setDownloads(Profile.personalID, to: URL(fileURLWithPath: "/tmp"))
        left.move(other.id, by: -1)
        left.rehome(other.id, to: other.home)
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(left.list.first?.name, "Work")
        XCTAssertEqual(left.list.last, .personal)
        XCTAssertEqual(right.list, list)
    }
}
