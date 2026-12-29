import Foundation
import XCTest
@testable import Search

/// Run alone in a fresh process. Both paths read the same temporary files
/// as a user's window. Each observation starts with an invalidated row.
@MainActor
final class SpaceLayoutTimingTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private struct Sample: Codable {
        let profiles, spaces, round: Int
        let readMs, rowMs: Double
    }

    func testColdSpaceListAndAllProfileRow() throws {
        guard let output = ProcessInfo.processInfo.environment["SEARCH_LAYOUT_SAMPLES"] else {
            throw XCTSkip("Opt-in profile and space read comparison")
        }
        guard Store.testing, Store.folder.path.hasPrefix(TestWorld.home.path + "/") else {
            return XCTFail("The timing fixture requires an isolated test world")
        }
        let disk = FileManager.default
        try disk.createDirectory(at: Store.folder, withIntermediateDirectories: true)
        let spacesFile = Store.file("spaces.json")
        let profilesFile = Store.file("profiles.json")
        let old = [spacesFile, profilesFile].map { ($0, try? Data(contentsOf: $0)) }
        let key = "spaces.orderKept"
        let previous = Store.settings.object(forKey: key)
        defer {
            for (file, bytes) in old {
                if let bytes { try? bytes.write(to: file, options: .atomic) }
                else { try? disk.removeItem(at: file) }
            }
            Store.settings.set(previous, forKey: key)
            Spaces.forgetCached()
        }
        Store.settings.removeObject(forKey: key)
        var results = [Sample]()
        for count in [1, 8, 32] {
            var profiles = [Profile.personal]
            var spaces = [Space.first()]
            for i in 0..<count {
                if i > 0 {
                    let id = UUID(), first = UUID()
                    profiles.append(Profile(id: id, name: "Group \(i)", home: first))
                    spaces.append(Space(id: first, name: "Home", colour: 0, profile: id))
                }
                for j in 1...5 {
                    spaces.append(Space(id: UUID(), name: "Space \(j)", colour: j,
                                        profile: i == 0 ? nil : profiles[i].id))
                }
            }
            try JSONEncoder().encode(profiles).write(to: profilesFile, options: .atomic)
            try JSONEncoder().encode(spaces).write(to: spacesFile, options: .atomic)
            let ids = profiles.map(\.id)
            for round in -1..<7 {
                Spaces.forgetCached()
                let start = DispatchTime.now().uptimeNanoseconds
                let read = Spaces.read(profile: profiles[count - 1].id)
                let middle = DispatchTime.now().uptimeNanoseconds
                let row = ids.flatMap { Spaces.cached(profile: $0) }
                let end = DispatchTime.now().uptimeNanoseconds
                XCTAssertEqual(read.map(\.id), spaces.suffix(6).map(\.id))
                XCTAssertEqual(row.map(\.id), spaces.map(\.id))
                if round >= 0 {
                    results.append(Sample(profiles: count, spaces: spaces.count, round: round,
                                          readMs: Double(middle - start) / 1e6,
                                          rowMs: Double(end - middle) / 1e6))
                }
            }
        }
        try JSONEncoder().encode(results).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}
