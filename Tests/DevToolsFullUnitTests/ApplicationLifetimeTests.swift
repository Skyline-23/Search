import XCTest
@testable import DevToolsFull

final class ApplicationLifetimeTests: XCTestCase {
    @MainActor
    func testCookieWriteExclusionSurvivesClosingTheDockOnlyWithinItsHost() {
        let host = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
        let other = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
        let writes = host.cookieWrites
        host.close()
        XCTAssertTrue(writes === host.cookieWrites)
        XCTAssertFalse(writes === other.cookieWrites)
    }

    func testDeletionOnlyLeavesTheOriginalDatabaseOrCache() {
        typealias Key = DeveloperApplicationView.LoadKey
        let page = URL(string: "https://example.test/data")
        for query in [DeveloperApplicationQuery(section: .indexedDB, database: "items"),
                      DeveloperApplicationQuery(section: .caches, cache: "pages")] {
            let original = Key(page: page, loading: false, refresh: 1, query: query)
            XCTAssertEqual(original.destination(afterDeletingContainerIn: original), .init(section: query.section))
            for other in [Key(page: page, loading: false, refresh: 1, query: .init(section: .cookies)),
                          Key(page: page, loading: false, refresh: 1, query: .init(section: .caches, cache: "other")),
                          Key(page: nil, loading: false, refresh: 1, query: query),
                          Key(page: page, loading: true, refresh: 1, query: query),
                          Key(page: page, loading: false, refresh: 2, query: query)] {
                XCTAssertNil(original.destination(afterDeletingContainerIn: other))
            }
        }
        let store = Key(page: page, loading: false, refresh: 0,
                        query: .init(section: .indexedDB, database: "items", store: "one"))
        XCTAssertNil(store.destination(afterDeletingContainerIn: store))
    }
}
