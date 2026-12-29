import AutofillRules
import Foundation
import XCTest

final class AutofillRulesTests: XCTestCase {
    private struct Account: SiteAccount {
        let user: String
        let sites: [String]
    }

    func testExactOriginAndUnambiguousNameRequiredForReplacement() {
        let origin = "https://login.example.org"
        let one = Account(user: "é", sites: ["https://login.example.org:443/path"])
        let two = Account(user: "é", sites: ["example.org"])
        XCTAssertTrue(AccountPolicy.canUpdate([one], user: "é", origin: origin))
        XCTAssertFalse(AccountPolicy.canUpdate([one, two], user: "é", origin: origin))
        XCTAssertFalse(AccountPolicy.canUpdate([one], user: "e\u{301}", origin: origin))
        XCTAssertFalse(AccountPolicy.canUpdate([two], user: "é", origin: origin))
        XCTAssertFalse(AccountPolicy.canUpdate([one], user: "é", origin: origin + ":8443"))
        XCTAssertFalse(AccountPolicy.same("e\u{301}", "é"))
        XCTAssertNil(AccountPolicy.saveOrigin(for: URL(string: "http://login.example.org/")))
        XCTAssertNil(AccountPolicy.offers(on: URL(string: origin), privateTab: true))
    }

    func testAccountRankingKeepsExactMatchesFirstAndNarrowModeSkipsSiblings() {
        let exact = Account(user: "B", sites: ["https://login.example.org"])
        let peer = Account(user: "A", sites: ["example.org"])
        let other = Account(user: "C", sites: ["example.net"])
        func domain(_ host: String) -> String { host.split(separator: ".").suffix(2).joined(separator: ".") }
        let all = [peer, other, exact]
        XCTAssertEqual(AccountPolicy.exactFirst(all, to: "login.example.org", registrable: domain), [exact, peer])
        XCTAssertEqual(AccountPolicy.exactFirst(all, to: "login.example.org", wide: false, registrable: domain), [exact])
        XCTAssertEqual(AccountPolicy.host(of: "android://account@app.example.org/"), "")
    }

    func testUnverifiedParentsAndOtherSiblingsDoNotOfferCodesOrPasskeys() {
        let isSuffix: (String) -> Bool = { ["com", "github.io"].contains($0) }
        XCTAssertTrue(AccountPolicy.codeBelongs("example.com", to: "login.example.com", isSuffix: isSuffix))
        XCTAssertFalse(AccountPolicy.codeBelongs("example.com", to: "login.example.com", isSuffix: nil))
        XCTAssertFalse(AccountPolicy.codeBelongs("a.example.com", to: "b.example.com", isSuffix: isSuffix))
        XCTAssertFalse(AccountPolicy.codeBelongs("github.io", to: "user.github.io", isSuffix: isSuffix))
        XCTAssertTrue(FramePolicy.fits("example.com", "example.com", isSuffix: nil))
        XCTAssertFalse(FramePolicy.fits("example.com", "login.example.com", isSuffix: nil))
        XCTAssertFalse(FramePolicy.fits("github.io", "user.github.io", isSuffix: isSuffix))
    }

    func testFrameAndAncestorsMustBeOnTheExpectedSite() {
        let page = URL(string: "https://www.example.com/")
        let check: (String) -> Bool = { $0 == "com" }
        func accepts(_ chain: [String]) -> Bool {
            FramePolicy.sameSiteFrame(scheme: "https", host: "login.example.com", as: page,
                                      ancestors: chain, isSuffix: check)
        }
        XCTAssertTrue(accepts(["https://app.example.com", "https://www.example.com"]))
        XCTAssertFalse(accepts(["https://other.com", "https://www.example.com"]))
        XCTAssertFalse(accepts(["http://www.example.com"]))
        XCTAssertFalse(accepts([]))
        XCTAssertTrue(FramePolicy.sameOrigin(scheme: "https", host: "www.example.com", port: 443, as: page))
        XCTAssertFalse(FramePolicy.sameOrigin(scheme: "https", host: "www.example.com", port: 8080, as: page))
    }
}
