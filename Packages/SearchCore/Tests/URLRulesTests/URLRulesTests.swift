import Foundation
import URLRules
import XCTest

final class URLRulesTests: XCTestCase {
    func testHistoryKeysPreservePathCaseAndQuerySpelling() throws {
        let url = try XCTUnwrap(URL(string: "HTTPS://user:pass@EXAMPLE.test/Case/%2f///?x=1&x=2#part"))
        XCTAssertEqual(AddressIdentity.identity(for: url), "https://example.test/Case/%2f?x=1&x=2")
        let kept = try XCTUnwrap(AddressIdentity.kept(url))
        XCTAssertNil(kept.user)
        XCTAssertNil(kept.password)
        XCTAssertEqual(kept.fragment, "part")
        XCTAssertEqual(kept.path(percentEncoded: true), "/Case/%2f///")
    }

    func testSearchPrefixesAreIndependentOfUserFacingAddresses() {
        XCTAssertEqual(AddressIdentity.stripped(" HTTPS://WwW.EXAMPLE.TEST/Team  "), "example.test/team")
        XCTAssertEqual(AddressIdentity.trail(of: "a.test/team/posts?next=1"),
                       ["a.test", "a.test/team", "a.test/team/posts", "a.test/team/posts?next=1"])
    }

    func testSameSiteNeedsAnActualPublicSuffixDecision() {
        let suffix: (String) -> Bool = { $0 == "co.uk" || $0 == "uk" }
        XCTAssertTrue(Registrable.sameSite("a.name.co.uk", "b.name.co.uk", isSuffix: suffix))
        XCTAssertFalse(Registrable.sameSite("a.co.uk", "b.co.uk", isSuffix: suffix))
        XCTAssertFalse(Registrable.sameSite("a.name.co.uk", "b.name.co.uk", isSuffix: nil))
        XCTAssertFalse(Registrable.sameSite("127.0.0.1", "127.0.0.2", isSuffix: suffix))
    }
}
