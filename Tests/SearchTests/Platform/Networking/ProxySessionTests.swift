import Foundation
import XCTest
@testable import Search

/// Deterministic interleavings at the point where URLSession construction
/// releases the cache lock. These sessions never make a network request.
final class ProxySessionTests: XCTestCase {
    func testASecondCompletionCannotEvictTheFirstSessionForTheSameSettings() {
        let cache = ProxySessions()
        let first = URLSession(configuration: .ephemeral)
        let slower = URLSession(configuration: .ephemeral)
        let result = cache.kept("probe") {
            XCTAssertTrue(first === cache.kept("probe") { first })
            return slower
        }
        XCTAssertTrue(result === first)
        XCTAssertTrue(first === cache.kept("probe") { XCTFail("expected a cache hit"); return slower })
    }

    func testAConfigurationChangeDuringCreationRetriesWithCurrentSettings() {
        let cache = ProxySessions()
        let stale = URLSession(configuration: .ephemeral)
        let fresh = URLSession(configuration: .ephemeral)
        var creations = 0
        let result = cache.kept("probe") {
            creations += 1
            if creations == 1 {
                cache.keep(nil)
                return stale
            }
            return fresh
        }
        XCTAssertTrue(result === fresh)
        XCTAssertTrue(fresh === cache.kept("probe") { XCTFail("expected a cache hit"); return stale })
        XCTAssertEqual(creations, 2)
    }

    func testConcurrentCallersShareOneSessionPerPurpose() async {
        let cache = ProxySessions()
        let sessions = await withTaskGroup(of: ObjectIdentifier.self) { callers in
            for _ in 0..<32 {
                callers.addTask { ObjectIdentifier(cache.session) }
            }
            var results = Set<ObjectIdentifier>()
            for await result in callers { results.insert(result) }
            return results
        }
        XCTAssertEqual(sessions, [ObjectIdentifier(cache.session)])
    }
}
