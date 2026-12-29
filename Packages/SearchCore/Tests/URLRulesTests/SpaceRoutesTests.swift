import Foundation
import XCTest
import URLRules

final class SpaceRoutesTests: XCTestCase {
    func testTheFirstMostSpecificRuleWinsEvenIfItsSpaceHasGone() throws {
        let broad = UUID(), first = UUID(), duplicate = UUID()
        let entries = [
            SpaceRoute(site: "example.org", space: broad),
            SpaceRoute(site: "work.example.org", space: first),
            SpaceRoute(site: "work.example.org", space: duplicate)
        ]
        let link = try XCTUnwrap(URL(string: "https://s.work.example.org/page"))
        let known = [broad: "Broad", duplicate: "Duplicate"]
        XCTAssertEqual(SpaceRoutes.match(link, in: entries)?.space, first)
        XCTAssertNil(SpaceRoutes.space(for: link, routes: entries, on: true, spaces: known))
        XCTAssertEqual(SpaceRoutes.space(forOutside: link, routes: entries, other: duplicate, on: true,
                                         spaces: known), "Duplicate")
        XCTAssertNil(SpaceRoutes.match(try XCTUnwrap(URL(string: "http://notexample.org/")), in: entries))
    }

    func testDisabledAndNonWebLinksDoNotReadTheDirectory() throws {
        let space = UUID()
        let route = SpaceRoute(site: "example.org", space: space)
        let web = try XCTUnwrap(URL(string: "https://example.org"))
        let mail = try XCTUnwrap(URL(string: "mailto:hello@example.org"))
        var reads = 0
        func directory() -> [UUID: String] { reads += 1; return [space: "Work"] }
        XCTAssertNil(SpaceRoutes.space(for: web, routes: [route], on: false, spaces: directory()))
        XCTAssertNil(SpaceRoutes.space(forOutside: mail, routes: [route], other: space, on: true, spaces: directory()))
        XCTAssertNil(SpaceRoutes.space(for: web, routes: [], on: true, spaces: directory()))
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(SpaceRoutes.space(forOutside: web, routes: [], other: space, on: true,
                                         spaces: directory()), "Work")
        XCTAssertEqual(reads, 1)
    }

    func testSavedDictionaryAndAddressNormalizationStayCompatible() throws {
        let id = UUID()
        for text in ["*.example.org", "WWW.Example.org.", " https://example.org/path "] {
            let rule = try XCTUnwrap(SpaceRoute(plist: ["site": text, "space": id.uuidString]))
            XCTAssertEqual(rule.site, "example.org")
            XCTAssertEqual(SpaceRoute(plist: rule.plist), rule)
        }
        XCTAssertNil(SpaceRoute(plist: ["site": "bad..domain", "space": id.uuidString]))
        XCTAssertNil(SpaceRoute(plist: ["site": "example.org", "space": "bad"]))
        XCTAssertEqual(SpaceRoutes.site("[::1]:3000"), "::1")
    }
}
