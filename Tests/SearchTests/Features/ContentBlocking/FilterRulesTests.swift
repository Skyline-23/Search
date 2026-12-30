import ContentRules
import WebKit
import XCTest

/// Compile and execute the generated rules in WebKit.
final class FilterRulesTests: XCTestCase {
    @MainActor
    func testLargeInputCompilesBothChunksWithTheSameExceptions() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try XCTUnwrap(WKContentRuleListStore(url: folder))
        let input = """
        ##.generic
        @@||generic.invalid^$generichide
        site.invalid##.specific
        @@||elements.invalid^$elemhide
        @@safe.js$script
        @@||document.invalid^$document
        """ + "\n" + String(repeating: "||ads.example.invalid^\n", count: 150_001)
        let result = FilterRules.convert(input)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(result.count, 150_007)
        XCTAssertEqual(result.chunks.map(\.count), [150_000, 11])
        let signatures = result.chunks.map { chunk in
            chunk.filter { action($0) == "ignore-previous-rules" }.map { rule in
                let match = trigger(rule)
                return (match["if-top-url"] as? [String])?.first ?? match["url-filter"] as? String
            }
        }
        XCTAssertEqual(signatures.map(\.count), [4, 4])
        XCTAssertEqual(signatures.first, signatures.last)
        let first = try XCTUnwrap(result.chunks.first)
        XCTAssertEqual(first.prefix(5).map(action),
                       ["css-display-none", "ignore-previous-rules", "css-display-none", "ignore-previous-rules", "block"])
        XCTAssertEqual(result.chunks.last?.prefix(3).map(action), ["ignore-previous-rules", "ignore-previous-rules", "block"])
        for (index, chunk) in result.chunks.enumerated() {
            let data = try JSONSerialization.data(withJSONObject: chunk, options: [.sortedKeys])
            let identifier = "large-input-\(index)"
            let list = try await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: String(decoding: data, as: UTF8.self))
            XCTAssertEqual(list?.identifier, identifier)
        }
    }

    @MainActor
    func testEasyListLikeRulesCompileInWebKit() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try XCTUnwrap(WKContentRuleListStore(url: folder))
        let converted = convertSingleChunk("""
        [Adblock Plus 2.0]
        ||ads.example.com^$third-party,script,image
        |https://example.com/ads^*pixel.js|
        |https://example.com/slot^
        /asset[0-9]+\\.png$/
        /ping.js$xmlhttprequest,media,font,stylesheet,subdocument,popup,websocket,other,ping
        pixel$domain=news.test|shop.test
        pixel$domain=~news.test
        ##.ads
        ##div[data-ad]
        news.test##.sponsor
        ~shop.test##.promoted
        @@||news.test^$generichide
        @@||other.test^$elemhide
        @@||example.com^$document
        @@|https://ads.example.com/allowed.js|$script
        """)
        XCTAssertEqual(converted.skipped, 0)
        let data = try JSONSerialization.data(withJSONObject: converted.rules)
        let list = try await store.compileContentRuleList(forIdentifier: "example", encodedContentRuleList: String(decoding: data, as: UTF8.self))
        XCTAssertEqual(list?.identifier, "example")
    }

    @MainActor
    func testWebKitAppliesEachCosmeticExceptionAtItsIntendedScope() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try XCTUnwrap(WKContentRuleListStore(url: folder))
        let converted = convertSingleChunk("""
        ##.generic
        ~never.invalid##.site
        @@||generic.invalid^$generichide
        @@||elements.invalid^$elemhide
        @@||document.invalid^$document
        """)
        let data = try JSONSerialization.data(withJSONObject: converted.rules)
        let compiled = try await store.compileContentRuleList(forIdentifier: "exceptions", encodedContentRuleList: String(decoding: data, as: UTF8.self))
        let config = WKWebViewConfiguration()
        config.userContentController.add(try XCTUnwrap(compiled))
        let web = WKWebView(frame: .zero, configuration: config)
        for (host, expected) in [("ordinary", "none,none"), ("generic", "block,none"),
                                 ("elements", "block,block"), ("document", "block,block")] {
            let url = try XCTUnwrap(URL(string: "https://\(host).invalid/"))
            web.loadHTMLString("<body id='\(host)'><div class='generic'></div><div class='site'></div></body>", baseURL: url)
            var display: String?
            for _ in 0..<500 {
                display = try? await web.evaluateJavaScript("""
                    document.body?.id === '\(host)' &&
                    Array.from(document.body.children, element => getComputedStyle(element).display).join(',')
                    """) as? String
                if display != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(display, expected, host)
        }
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
}
