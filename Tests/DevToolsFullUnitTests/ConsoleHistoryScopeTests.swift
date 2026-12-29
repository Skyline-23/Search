import XCTest
@testable import DevToolsFull

final class ConsoleHistoryScopeTests: XCTestCase {
    @MainActor
    func testPrivateAndDisconnectedConsolesNeverUpdateNormalHistory() {
        let store = DevMemoryDefaults()
        let host = DeveloperTools(defaults: store, owner: nil)
        let first = host.console(isPrivate: false)
        first.remember("normal")
        first.settings.showTimestamps = true
        first.disconnect()
        first.remember("late")
        let hidden = host.console(isPrivate: true)
        XCTAssertTrue(hidden.history.isEmpty)
        hidden.remember("private")
        XCTAssertEqual(hidden.history, ["private"])
        XCTAssertTrue(host.console(isPrivate: true).history.isEmpty)
        XCTAssertEqual(host.console(isPrivate: false).history, ["normal"])

        // A new host with the same settings can load options, never history.
        let reopened = DeveloperTools(defaults: store, owner: nil).console(isPrivate: false)
        XCTAssertTrue(reopened.settings.showTimestamps)
        XCTAssertTrue(reopened.history.isEmpty)
        let other = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
        XCTAssertFalse(other.console(isPrivate: false).settings.showTimestamps)
    }

    @MainActor
    func testNormalSessionsReuseOnlyTheMostRecentDistinctEntries() {
        let host = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
        let first = host.console(isPrivate: false)
        for i in 0...300 { first.remember(String(i)) }
        first.remember("300")
        let entries = host.console(isPrivate: false).history
        XCTAssertEqual(entries, (1...300).map(String.init))
    }
}
