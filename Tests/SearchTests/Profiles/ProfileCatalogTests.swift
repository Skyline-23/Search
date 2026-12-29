import Combine
import Foundation
import XCTest
@testable import Search

@MainActor
final class ProfileCatalogTests: XCTestCase {
    @MainActor
    private final class Source: ProfileStorage, ProfileDeleting {
        var steps = [String]()
        var writes = [[Profile]]()
        private let initial: [Profile]
        var saved: [Profile] { writes.last ?? initial }

        init(_ initial: [Profile] = [.personal]) { self.initial = initial }
        func loadProfiles() -> [Profile] { saved }

        func saveProfiles(_ profiles: [Profile]) {
            writes.append(profiles)
            steps.append("save")
        }

        func remove(_ id: UUID) {
            XCTAssertEqual(saved.last?.id, id)
            steps.append("cleanup")
        }
    }

    func testCreatingAndRemovingAProfileBracketItsHomeAndCleanup() {
        let source = Source()
        var homes = [Space]()
        let profiles = Profiles(storage: source, deletion: source)
        let receipt = profiles.changes.sink { edit in
            guard case .added(let home) = edit else { return }
            XCTAssertEqual(source.saved.last?.home, home.id)
            XCTAssertEqual(source.saved.last?.id, home.profile)
            homes.append(home)
            source.steps.append("home")
        }
        defer { receipt.cancel() }
        let work = profiles.add(named: "A", home: Space(id: UUID(), name: "Start", colour: 3))
        XCTAssertEqual(homes.first?.sharesSignIns, true)
        profiles.delete(Profile.personalID)
        profiles.delete(UUID())
        profiles.delete(work.id)
        profiles.delete(work.id)
        XCTAssertEqual(source.saved, [.personal])
        XCTAssertEqual(source.steps, ["save", "home", "cleanup", "save"])
    }

    func testUnrelatedCataloguesCanShareAnIdentifierWithoutSharingWrites() {
        let other = Profile(id: UUID(), name: "Lab", home: UUID())
        let list: [Profile] = [.personal, other]
        let a = Source(list), b = Source(list)
        let left = Profiles(storage: a, deletion: a)
        let right = Profiles(storage: b, deletion: b)
        left.rename(other.id, to: "  ")
        left.rename(other.id, to: "  Work  ")
        left.setDownloads(Profile.personalID, to: URL(fileURLWithPath: "/tmp"))
        left.move(other.id, by: -1)
        left.rehome(other.id, to: other.home)
        XCTAssertEqual(a.writes.count, 2)
        XCTAssertEqual(a.steps, ["save", "save"])
        XCTAssertTrue(b.steps.isEmpty)
        XCTAssertEqual(left.list.first?.name, "Work")
        XCTAssertEqual(left.list.last, .personal)
        XCTAssertEqual(right.list, list)
    }
}
