import Foundation
import XCTest
@testable import ContentRules

final class BuiltInRulesTests: XCTestCase {
    func testNetworkFilterMatchesOnlyTheListedHostAndItsSubdomains() throws {
        let pattern = try NSRegularExpression(pattern: BuiltInRules.networkFilter(for: "segment.com"))
        for url in ["https://segment.com/track", "http://segment.com/track",
                    "https://cdn.segment.com/track", "https://a.b.segment.com/track",
                    "https://segment.com:8443/track", "https://segment.com/",
                    "https://segment.com/?event=test", "https://segment.com/#event"] {
            XCTAssertNotNil(pattern.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)), url)
        }
        for url in ["https://segment.company/app.js", "https://cdn.segment.company/app.js",
                    "https://segment.com.example/app.js", "https://segment.com-example/app.js",
                    "https://notsegment.com/app.js", "https://example.com/segment.com/track",
                    "https://segmentXcom/app.js", "ftp://segment.com/track"] {
            XCTAssertNil(pattern.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)), url)
        }
    }

    func testEncodingIsStableAndDoesNotRetainOtherApplicationsSites() throws {
        let production = try BuiltInRules().encoded()
        let sample = BuiltInRules(youtubeHosts: ["video.test"], soundCloudHosts: ["audio.test"], redditHosts: ["feed.test"])
        let local = try sample.encoded()
        XCTAssertNotEqual(production, local)
        XCTAssertEqual(production, try BuiltInRules().encoded())
        for host in ["video.test", "audio.test", "feed.test"] {
            XCTAssertTrue(String(decoding: local, as: UTF8.self).contains("*" + host))
            XCTAssertFalse(String(decoding: production, as: UTF8.self).contains(host))
        }
    }
}
