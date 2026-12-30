import URLRules
import XCTest

final class OpenSearchTests: XCTestCase {
    func testTheSiteOwnsItsTemplateAcrossSubdomainsButNotAcrossTenants() {
        let suffixes: Set<String> = ["test", "pages.test"]
        let site = "one.pages.test"
        XCTAssertTrue(OpenSearch.sameSite("https://find.one.pages.test/q?q=%s", site, isSuffix: suffixes.contains))
        XCTAssertFalse(OpenSearch.sameSite("https://two.pages.test/", site, isSuffix: suffixes.contains))
        XCTAssertFalse(OpenSearch.sameSite("https://pages.test/", site, isSuffix: suffixes.contains))
        XCTAssertFalse(OpenSearch.sameSite("https://one.pages.test.other.test/", site, isSuffix: suffixes.contains))
    }

    func testWithoutSuffixDataOnlyTheNormalizedHostIsAllowed() {
        let site = "www.books.test/catalog"
        XCTAssertTrue(OpenSearch.sameSite("https://WWW.Books.test/?q=%s", site, isSuffix: nil))
        XCTAssertTrue(OpenSearch.sameSite("http://books.test/?q=%s", site, isSuffix: nil))
        XCTAssertFalse(OpenSearch.sameSite("https://search.books.test", site, isSuffix: nil))
        XCTAssertFalse(OpenSearch.sameSite("file://books.test/a", site, isSuffix: nil))
        XCTAssertFalse(OpenSearch.sameSite("/no-host", site, isSuffix: nil))
    }

    func testTheFirstHTMLGetSuppliesOnlyATemplate() {
        let data = Data("""
        <OpenSearchDescription xmlns:os="urn:opensearch">
          <ShortName>Another site's name</ShortName>
          <Url type="application/json" template="https://books.test/data?q={searchTerms}"/>
          <Url type="text/html" method="post" template="https://books.test/post?q={searchTerms}"/>
          <os:Url type="text/html" template="https://books.test/?q={searchTerms}&amp;lang={language?}"/>
          <Url type="text/html" template="https://books.test/second?q={searchTerms}"/>
        </OpenSearchDescription>
        """.utf8)
        XCTAssertEqual(OpenSearch.template(in: data), "https://books.test/?q=%s&lang=")
    }

    func testUnrepresentableAndMalformedDescriptionsAreRefused() {
        for query in ["plain", "{searchTerms}{searchTerms}", "{searchTerms}&amp;n={count}"] {
            let xml = #"<Url type="text/html" template="https://books.test/?q=\#(query)"/>"#
            XCTAssertNil(OpenSearch.template(in: Data(xml.utf8)))
        }
        XCTAssertNil(OpenSearch.template(in: Data("<Url".utf8)))
    }
}
