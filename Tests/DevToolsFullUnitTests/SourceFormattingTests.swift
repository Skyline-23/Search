import XCTest
@testable import DevToolsFull

final class SourceFormattingTests: XCTestCase {
    @MainActor
    func testDismissedURLsAreRememberedByOneHostAndNeverSharedWithAPrivateDock() {
        let host = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
        let other = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
        func open(_ choices: SourceFormattingChoices) -> SourceDocument {
            SourceDocument(text: "a", url: "https://example.test/script.js", type: "Script", choices: choices)
        }
        open(host.sourceFormatting(isPrivate: false)).dismissOffer()
        XCTAssertTrue(open(host.sourceFormatting(isPrivate: false)).offerDismissed)
        XCTAssertFalse(open(other.sourceFormatting(isPrivate: false)).offerDismissed)
        let isolated = host.sourceFormatting(isPrivate: true)
        XCTAssertFalse(open(isolated).offerDismissed)
        open(isolated).dismissOffer()
        XCTAssertTrue(open(isolated).offerDismissed)
        XCTAssertFalse(open(host.sourceFormatting(isPrivate: true)).offerDismissed)
    }
}
