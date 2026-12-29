import XCTest
@testable import Search

@MainActor
final class SiteSearchTests: XCTestCase {
    func testHistoryClearRejectsLateSiteDescriptionsAndPendingWrites() async throws {
        final class Descriptions: SiteDescriptions {
            weak var clearOnRead: LearnedSites?
            var reads = 0

            func template(at description: URL, for host: String) async -> String? {
                reads += 1
                clearOnRead?.forget()
                return "https://\(host)/?q=%s"
            }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let writer = FileWriter(backups: nil)
        defer { writer.drain(); try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sites.json")
        let descriptions = Descriptions()
        let sites = LearnedSites(file: file, writer: writer, descriptions: descriptions)
        let url = try XCTUnwrap(URL(string: "https://local.example/"))
        let page = sites.generation
        sites.forget()
        await sites.learn(from: url, description: url, since: page)
        XCTAssertEqual(descriptions.reads, 0)
        descriptions.clearOnRead = sites
        await sites.learn(from: url, description: url, since: sites.generation)
        XCTAssertEqual(descriptions.reads, 1)
        XCTAssertTrue(sites.learned.isEmpty)
        descriptions.clearOnRead = nil
        await sites.learn(from: url, description: url, since: sites.generation)
        XCTAssertEqual(sites.suggestions(for: Profile.personalID).map(\.host), ["local.example"])
        XCTAssertTrue(sites.suggestions(for: UUID()).isEmpty)
        sites.forget()
        writer.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testLearnedSitesBelongToOneApplication() {
        let first = isolatedWindows(), second = isolatedWindows()
        let sites = first.pageServices.learnedSites
        let other = second.pageServices.learnedSites
        sites.adopt(host: "local.example", template: "https://local.example/?q=%s")
        XCTAssertTrue(other.learned.isEmpty)
        other.forget()
        XCTAssertEqual(sites.learned.map(\.host), ["local.example"])
    }

    func testKeywordSiteShortcutCanBeOfferedByItsKeyword() throws {
        let keyword = Keyword(keyword: "grk", template: "https://grok.com/?q=%s")

        let site = try XCTUnwrap(SiteSearch.match("gr", learned: [], keywords: [keyword]))

        XCTAssertEqual(site.name, "Grok")
        XCTAssertEqual(site.host, "grok.com")
        XCTAssertEqual(site.template, keyword.template)
        XCTAssertEqual(site.aliases, ["grk"])
    }

    func testPathSearchKeepsAnEncodedSlash() throws {
        let url = try XCTUnwrap(URL(string: "https://open.spotify.com/search/AC%2FDC"))
        XCTAssertEqual(SiteSearch.words(in: url, searchedOn: spotify), "AC/DC")
    }

    func testPathSearchDecodesAnEncodedSpace() throws {
        let url = try XCTUnwrap(URL(string: "https://open.spotify.com/search/daft%20punk"))
        XCTAssertEqual(SiteSearch.words(in: url, searchedOn: spotify), "daft punk")
    }

    func testPathSearchRejectsASubpage() throws {
        let url = try XCTUnwrap(URL(string: "https://open.spotify.com/search/a/b"))
        XCTAssertNil(SiteSearch.words(in: url, searchedOn: spotify))
    }

    private let spotify = SearchSite(name: "Spotify", host: "open.spotify.com",
                                     template: "https://open.spotify.com/search/%s")
}
