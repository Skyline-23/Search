import XCTest
@testable import DevToolsFull

final class ConsoleLifetimeTests: XCTestCase {
    func testRepeatedMessageSharesDerivedTextUntilTheLastReaderReleasesIt() {
        weak var released: ConsoleLineCache?
        do {
            let first = DeveloperToolsSession.ConsoleLine(level: "info", text: "one", url: "a")
            var repeated = first
            repeated.repeatCount += 1
            XCTAssertNotEqual(first, repeated)
            XCTAssertTrue(first.cache === repeated.cache)
            released = first.cache
            XCTAssertEqual(ConsoleLayout.searchableText(first), "one a")
            XCTAssertEqual(repeated.cache.searchableText { "unexpected" }, "one a")
            XCTAssertNil(ConsoleLayout.similarKey(first))
            XCTAssertNil(repeated.cache.similarKey { "unexpected" })
        }
        XCTAssertNil(released)
    }

    func testIndependentMessagesDoNotKeepOrReuseOneAnothersContents() {
        let left = DeveloperToolsSession.ConsoleLine(level: "info", text: "one")
        let right = DeveloperToolsSession.ConsoleLine(level: "info", text: "two")
        XCTAssertFalse(left.cache === right.cache)
        XCTAssertEqual(ConsoleLayout.searchableText(left), "one ")
        XCTAssertEqual(ConsoleLayout.searchableText(right), "two ")
    }
}
