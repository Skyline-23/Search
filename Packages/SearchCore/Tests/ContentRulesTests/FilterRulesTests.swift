import Foundation
import XCTest
@testable import ContentRules

final class FilterRulesTests: XCTestCase {
    func testDomainAnchorOnlyMatchesTheHostAndItsSubdomains() throws {
        let result = convertSingleChunk("||ads.example.com^")
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(result.rules.count, 1)
        let patterns = try result.rules.map { try NSRegularExpression(pattern: XCTUnwrap(trigger($0)["url-filter"] as? String)) }
        for url in ["https://ads.example.com/x", "https://sub.ads.example.com/", "http://ads.example.com/",
                    "https://ads.example.com:8443/x", "wss://ads.example.com/socket"] {
            XCTAssertTrue(matches(patterns, url), url)
        }
        for url in ["https://notads.example.com/", "https://ads.example.com.evil.test/",
                    "https://example.com/ads.example.com/x", "https://ads.example.com@evil.test/"] {
            XCTAssertFalse(matches(patterns, url), url)
        }
        XCTAssertTrue(matches(patterns, "https://ads.example.com:123@evil.test/"),
                      "A colon after the host pattern counts as a boundary even inside userinfo")
        for url in ["https://user@ads.example.com/", "https://user:pw@sub.ads.example.com:8443/x",
                    "https://a.b@ads.example.com/"] {
            XCTAssertTrue(matches(patterns, url), "credentials before the host must not hide it: \(url)")
        }
        for url in ["https://user@notads.example.com/", "https://ads.example.com.evil.test@x.test/",
                    "https://evil.test/?u=.ads.example.com/", "https://evil.test/@ads.example.com/"] {
            XCTAssertFalse(matches(patterns, url), url)
        }
    }

    func testDomainOnlyExceptionNeverReachesIntoCredentials() throws {
        let result = convertSingleChunk("@@||good.example.com^")
        XCTAssertEqual(result.rules.count, 1)
        let patterns = try result.rules.map { try NSRegularExpression(pattern: XCTUnwrap(trigger($0)["url-filter"] as? String)) }
        for url in ["https://good.example.com/", "https://sub.good.example.com:8443/x", "https://user@good.example.com/"] {
            XCTAssertTrue(matches(patterns, url), url)
        }
        for url in ["https://good.example.com:123@tracker.test/", "https://good.example.com@tracker.test/",
                    "https://notgood.example.com/", "https://good.example.com.tracker.test/"] {
            XCTAssertFalse(matches(patterns, url), url)
        }
    }

    func testDomainAnchorWithPathKeepsTheLongPrefix() throws {
        let result = convertSingleChunk("||ads.example.com/path")
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(result.rules.count, 1)
        let pattern = try XCTUnwrap(result.rules.first.flatMap { trigger($0)["url-filter"] as? String })
        XCTAssertEqual(pattern, #"^[a-z][a-z0-9+.\-]*://([^/?#@]+@)?([^/:?#@]+\.)?ads\.example\.com/path"#)
    }

    func testDomainOnlyPatternIsShortAndHasNoAlternation() throws {
        let result = convertSingleChunk("||ads.example.com^")
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(result.rules.count, 1)
        let pattern = try XCTUnwrap(result.rules.first.flatMap { trigger($0)["url-filter"] as? String })
        XCTAssertFalse(pattern.contains("|"))
        XCTAssertLessThan(pattern.count, 60)
    }

    func testNetworkOptionsAndExceptionOrdering() throws {
        let result = convertSingleChunk("""
        @@||example.com^$document
        @@safe.js$script
        blocked.js$third-party,script,match-case
        other$1p,xhr,important
        """)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(result.rules.map(action), ["block", "block", "ignore-previous-rules", "ignore-previous-rules"])
        let block = trigger(result.rules[0])
        XCTAssertEqual(block["load-type"] as? [String], ["third-party"])
        XCTAssertEqual(block["resource-type"] as? [String], ["script"])
        XCTAssertEqual(block["url-filter-is-case-sensitive"] as? Bool, true)
        XCTAssertEqual(trigger(result.rules[1])["load-type"] as? [String], ["first-party"])
        XCTAssertEqual(trigger(result.rules[1])["resource-type"] as? [String], ["fetch", "raw"])
        let document = trigger(result.rules[2])
        XCTAssertEqual(document["url-filter"] as? String, ".*")
        let top = try XCTUnwrap(document["if-top-url"] as? [String])
        XCTAssertTrue(matches(try top.map { try NSRegularExpression(pattern: $0) }, "https://www.example.com/"))
    }

    func testNetworkDomainOptionsAndCosmetics() {
        let result = convertSingleChunk("""
        resource$domain=example.com|news.test
        another$domain=~example.com
        ##.generic
        ##.also-generic
        a.com,b.com##.site
        ~a.com##.outside
        """)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(result.rules.count, 5)
        XCTAssertEqual(result.rules[0]["action"] as? [String: String],
                       ["type": "css-display-none", "selector": ".generic, .also-generic"])
        XCTAssertEqual(trigger(result.rules[1])["if-domain"] as? [String], ["*a.com", "*b.com"])
        XCTAssertEqual(trigger(result.rules[2])["unless-domain"] as? [String], ["*a.com"])
        XCTAssertEqual(trigger(result.rules[3])["if-domain"] as? [String], ["*example.com", "*news.test"])
        XCTAssertEqual(trigger(result.rules[4])["unless-domain"] as? [String], ["*example.com"])
    }

    func testCosmeticExceptionsRunBeforeNetworkRules() {
        let result = convertSingleChunk("""
        @@||site.test^$elemhide
        @@||site.test^$generichide
        site.test##.site
        ##.generic
        ads.js
        """)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(result.rules.map(action),
                       ["css-display-none", "ignore-previous-rules", "css-display-none", "ignore-previous-rules", "block"])
        XCTAssertNotNil(trigger(result.rules[1])["if-top-url"])
        XCTAssertNotNil(trigger(result.rules[3])["if-top-url"])
    }

    func testAnchorsSeparatorsWildcardsAndSafeRegex() throws {
        let result = convertSingleChunk("""
        |https://example.com/ads^*pixel.js|
        /asset[0-9]+\\.png$/
        """)
        XCTAssertEqual(result.skipped, 0)
        let patterns = try result.rules.map { try NSRegularExpression(pattern: XCTUnwrap(trigger($0)["url-filter"] as? String)) }
        XCTAssertTrue(matches([patterns[0]], "https://example.com/ads/a/pixel.js"))
        XCTAssertFalse(matches([patterns[0]], "https://example.com/adstuff/pixel.js"))
        XCTAssertFalse(matches([patterns[0]], "https://example.com/ads/a/pixel.js?x"))
        XCTAssertTrue(matches([patterns[1]], "https://example.com/asset20.png"))
    }

    func testCommentsAndUnsupportedLines() {
        let result = convertSingleChunk("""
        [Adblock Plus 2.0]
        ! A comment

        supported
        a.com##+js(something)
        a.com#?#.procedural
        a.com##p:has-text(Example)
        a.com##^script
        a.com#@#.slot
        thing$redirect=noop
        thing$csp=none
        thing$removeparam=x
        thing$header=x
        thing$domain=a.com|~b.com
        /x|y/
        /x{4}/
        /\\d+/
        /\\btrack/
        café
        """)
        XCTAssertEqual(result.rules.count, 1)
        XCTAssertEqual(result.skipped, 15)
    }

    func testOverallCapCountsRulesBeyondEightChunksAsSkipped() {
        let exceptions = String(repeating: "@@allowed.js\n", count: 149_999)
        let blocks = String(repeating: "pixel.js\n", count: 10)
        let result = FilterRules.convert(exceptions + blocks)
        XCTAssertEqual(result.chunks.map(\.count), Array(repeating: 150_000, count: 8))
        XCTAssertEqual(result.count, 150_007)
        XCTAssertEqual(result.skipped, 2)
    }

    private func convertSingleChunk(_ input: String) -> (rules: [FilterRules.Rule], skipped: Int) {
        let result = FilterRules.convert(input)
        XCTAssertEqual(result.chunks.count, 1)
        return (result.chunks.first ?? [], result.skipped)
    }

    private func trigger(_ rule: [String: Any]) -> [String: Any] {
        rule["trigger"] as? [String: Any] ?? [:]
    }

    private func action(_ rule: [String: Any]) -> String? {
        (rule["action"] as? [String: String])?["type"]
    }

    private func matches(_ patterns: [NSRegularExpression], _ url: String) -> Bool {
        patterns.contains { $0.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil }
    }
}
