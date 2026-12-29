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
}
