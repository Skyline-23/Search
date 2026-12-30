import Combine
import WebKit
import XCTest
@testable import DevToolsFull

final class SourceMapSelectionTests: XCTestCase {
    @MainActor
    func testManualSourceMapExpiresOnNavigationReplacementOrDisconnect() throws {
        _ = NSApplication.shared
        let tools = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        let session = tools.open(web: web, panel: .sources)
        let maps = session.sourceMaps
        let url = "https://example.test/app.js"
        let source = #"{"version":3,"sources":["app.ts"],"names":[],"mappings":"AAAA"}"#
        let reference = "data:application/json;base64," + Data(source.utf8).base64EncodedString()
        let expired = maps.destination(for: url, css: false)
        let original = PassthroughSubject<String, Never>()
        expired.accept(original.eraseToAnyPublisher())
        maps.handle("Page.frameNavigated", params: ["frame": ["id": "new"]], targetID: nil)
        original.send(reference)
        expired.accept(Just(reference).eraseToAnyPublisher())
        XCTAssertTrue(maps.resourceLog.list.records.isEmpty)

        let next = maps.destination(for: url, css: false)
        let first = PassthroughSubject<String, Never>()
        let second = PassthroughSubject<String, Never>()
        next.accept(first.eraseToAnyPublisher())
        next.accept(second.eraseToAnyPublisher())
        first.send(reference)
        XCTAssertTrue(maps.resourceLog.list.records.isEmpty)
        second.send(reference)
        second.send(reference)
        XCTAssertEqual(maps.resourceLog.list.records.count, 1)
        tools.close()
        next.accept(Just(reference).eraseToAnyPublisher())
        XCTAssertEqual(maps.resourceLog.list.records.count, 1)
    }
}
