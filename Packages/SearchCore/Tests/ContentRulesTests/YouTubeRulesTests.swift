import Foundation
import XCTest
@testable import ContentRules

final class YouTubeRulesTests: XCTestCase {
    func testRulesBlockAdPathsAndNeverTheVideo() throws {
        let filters = YouTubeRules.rules(sites: BuiltInRules().youtube)
            .filter { ($0["action"] as? [String: Any])?["type"] as? String == "block" }
            .compactMap { ($0["trigger"] as? [String: Any])?["url-filter"] as? String }
        let patterns = try filters.map { try NSRegularExpression(pattern: $0) }
        func blocked(_ url: String) -> Bool {
            patterns.contains { $0.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil }
        }
        for url in ["https://www.youtube.com/api/stats/ads?ver=2", "https://www.youtube.com/pagead/adview?x",
                    "https://www.youtube.com/ptracking?pltype=adhost", "https://www.youtube.com/get_midroll_info?ei=1",
                    "https://www.youtube.com/youtubei/v1/player/ad_break?key=1", "https://www.youtube.com/pcs/activeview?x",
                    "https://s.youtube.com/api/stats/qoe?event=streamingstats&adformat=15_2",
                    "https://www.google.com/pagead/lvz?x", "https://imasdk.googleapis.com/js/sdkloader/ima3.js"] {
            XCTAssertTrue(blocked(url), url)
        }
        for url in ["https://rr1---sn-abc.googlevideo.com/videoplayback?expire=1&itag=18",
                    "https://www.youtube.com/youtubei/v1/player?key=1", "https://www.youtube.com/youtubei/v1/next?key=1",
                    "https://www.youtube.com/api/stats/watchtime?x", "https://www.youtube.com/api/stats/playback?x",
                    "https://s.youtube.com/api/stats/qoe?event=streamingstats&fmt=18",
                    "https://www.youtube.com/watch?v=pagead", "https://i.ytimg.com/vi/x/hqdefault.jpg",
                    "https://example.com/api/stats/ads", "https://notyoutube.com/pagead/x"] {
            XCTAssertFalse(blocked(url), url)
        }
    }

    func testSponsoredTilesAreHiddenOnlyOnYouTube() throws {
        let hiding = YouTubeRules.rules(sites: BuiltInRules().youtube).filter { ($0["action"] as? [String: Any])?["type"] as? String == "css-display-none" }
        XCTAssertEqual(hiding.count, 1)
        let rule = try XCTUnwrap(hiding.first)
        let sites = try XCTUnwrap((rule["trigger"] as? [String: Any])?["if-domain"] as? [String])
        XCTAssertTrue(sites.contains("*youtube.com"))
        let selector = try XCTUnwrap((rule["action"] as? [String: Any])?["selector"] as? String)
        XCTAssertTrue(selector.contains("ytd-rich-item-renderer:has(> #content > ytd-ad-slot-renderer)"))
        // A regular tile is never hidden by its name alone.
        for part in selector.components(separatedBy: ", ") where part.hasPrefix("ytd-rich-item-renderer") {
            XCTAssertTrue(part.contains(":has("), part)
        }
    }

    func testAdStatusExceptionMatchesYouTubeFramesIncludingEmbeds() throws {
        let rule = try XCTUnwrap(YouTubeRules.rules(sites: BuiltInRules().youtube).first {
            ($0["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules"
        })
        let trigger = try XCTUnwrap(rule["trigger"] as? [String: Any])
        XCTAssertEqual(trigger["url-filter"] as? String, "^https?://static\\.doubleclick\\.net/instream/ad_status\\.js")
        XCTAssertNil(trigger["if-domain"], "if-domain checks the main frame and misses embedded players (#1752)")
        let framePatterns = try XCTUnwrap(trigger["if-frame-url"] as? [String])
        let regexes = try framePatterns.map { try NSRegularExpression(pattern: $0) }
        func matchesFrame(_ url: String) -> Bool {
            regexes.contains { $0.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil }
        }
        for url in [
            "https://www.youtube.com/watch?v=iNSki_etMhI",
            "https://youtube.com/watch?v=iNSki_etMhI",
            "https://m.youtube.com/watch?v=iNSki_etMhI",
            "https://www.youtube.com/embed/iNSki_etMhI",
            "https://www.youtube-nocookie.com/embed/iNSki_etMhI",
            "https://youtube-nocookie.com/embed/iNSki_etMhI",
            "https://www.youtube.com:443/embed/iNSki_etMhI",
        ] {
            XCTAssertTrue(matchesFrame(url), url)
        }
        for url in [
            "https://channel.panasonic.com/contents/24168",
            "https://channel.panasonic.com/?url=https://www.youtube.com/embed/iNSki_etMhI",
            "https://notyoutube.com/embed/iNSki_etMhI",
            "https://youtube.com.example.com/embed/iNSki_etMhI",
            "https://youtube-nocookie.com.example.com/embed/iNSki_etMhI",
            "https://youtube.com:x@example.com/embed/iNSki_etMhI",
            "https://www.youtube.com:1@example.com/embed/iNSki_etMhI",
            "https://youtube-nocookie.com:x@example.com/embed/iNSki_etMhI",
            "https://youtube.com.example.com:443/embed/iNSki_etMhI",
            "https://example.com/?.youtube.com/embed/iNSki_etMhI",
            "https://example.com/#.youtube.com/",
            "https://example.com/youtube.com/embed/iNSki_etMhI",
        ] {
            XCTAssertFalse(matchesFrame(url), url)
        }
    }
}
