import ContentRules
import XCTest

final class FilterResponsesTests: XCTestCase {
    private let rules = """
    ||alpha.example/events/$xhr,redirect=noopjson
    ||alpha.example/events/
    /record?kind=sample$xmlhttprequest
    /record?kind=sample$redirect=noopjson,domain=alpha.example|beta.example,xmlhttprequest
    @@||alpha.example/events/keep$xhr
    @@||other.example/events/
    @@/record?kind=sample$domain=beta.example
    @@||alpha.example/account$document
    """

    func testOnlySupportedScopedRulesQualify() {
        let result = FilterRules.convert(rules)
        XCTAssertEqual(result.skipped, 0)
        let responses = result.responses
        XCTAssertNotNil(responses.script(for: "alpha.example"))
        XCTAssertNotNil(responses.script(for: "beta.example"))
        XCTAssertNil(responses.script(for: "notalpha.example"))
        XCTAssertNil(responses.script(for: "other.example"))
        for text in [
            "||alpha.example/events/",
            "||alpha.example/events/$xhr,redirect=https://other.example",
            "||alpha.example/events/$script,redirect=noopjs",
            "||alpha.example/events/$xhr,redirect=noopjson,redirect=nooptext",
            "||alpha.example/a*b*c$xhr,redirect=noopjson",
            "||alpha.example/events/$image\n||alpha.example/events/$xhr,redirect-rule=noopjson",
            "||alpha.example/events/$xhr,redirect-rule=noopjson",
            "/record*send\n/record*send$xhr,redirect=noopjson,domain=alpha.example",
            "/record\n/record$xhr,redirect=noopjson",
            "/record\n/record$xhr,redirect=noopjson,domain=alpha.example,third-party",
            "/record\n/record$xhr,redirect=noopjson,domain=alpha.example|~beta.example"
        ] {
            XCTAssertNil(FilterRules.convert(text).responses.script(for: "alpha.example"), text)
        }
    }

    func testRedirectSuppliesABlockAndConditionalRedirectNeedsOne() throws {
        let direct = FilterRules.convert("||alpha.example/events/$redirect=noop.json")
        XCTAssertEqual(direct.count, 1)
        XCTAssertEqual(direct.skipped, 0)
        let rule = try XCTUnwrap(direct.chunks.first?.first)
        let trigger = try XCTUnwrap(rule["trigger"] as? FilterRules.Rule)
        XCTAssertEqual(trigger["resource-type"] as? [String], ["fetch", "raw"])
        XCTAssertEqual(trigger["load-type"] as? [String], ["first-party"])
        XCTAssertEqual(trigger["if-domain"] as? [String], ["*alpha.example"])
        XCTAssertEqual(rule["action"] as? [String: String], ["type": "block"])
        XCTAssertNotNil(direct.responses.script(for: "sub.alpha.example"))
        let conditional = "||alpha.example/events/$xhr,redirect-rule=nooptext"
        let block = "||alpha.example/events/$xmlhttprequest"
        for input in [conditional + "\n" + block, block + "\n" + conditional] {
            let result = FilterRules.convert(input)
            XCTAssertEqual(result.count, 1)
            XCTAssertEqual(result.skipped, 0)
            XCTAssertNotNil(result.responses.script(for: "alpha.example"))
        }
        let scoped = "||alpha.example/events/$domain=alpha.example,xmlhttprequest,1p"
        XCTAssertNotNil(FilterRules.convert(scoped + "\n" + conditional).responses.script(for: "alpha.example"))
        for narrower in ["3p", "image", "match-case", "domain=beta.example"] {
            let rules = FilterRules.convert("||alpha.example/events/$" + narrower + "\n" + conditional)
            XCTAssertNil(rules.responses.script(for: "alpha.example"), narrower)
        }
        let alone = FilterRules.convert(conditional)
        XCTAssertTrue(alone.chunks.isEmpty)
        XCTAssertEqual(alone.skipped, 1)
        XCTAssertNil(alone.responses.script(for: "alpha.example"))
    }

    func testExceptionsCanExcludeOneSiteOrTheWholePair() {
        let pair = """
        /log$xhr,redirect=noopjson,domain=alpha.example|beta.example
        /log$xhr
        """
        let allow = FilterRules.convert(pair + "\n@@||alpha.example^$document").responses
        XCTAssertNil(allow.script(for: "alpha.example"))
        XCTAssertNotNil(allow.script(for: "beta.example"))
        let both = FilterRules.convert(pair + "\n@@/^[a-z]+:/$xhr")
        XCTAssertNil(both.responses.script(for: "alpha.example"))
        XCTAssertNil(both.responses.script(for: "beta.example"))
        XCTAssertEqual(both.skipped, 0)
    }
}
