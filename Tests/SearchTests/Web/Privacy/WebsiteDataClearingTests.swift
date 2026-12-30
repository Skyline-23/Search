import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class WebsiteDataClearingTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func waitForClear(_ result: AnyPublisher<Void, Never>) async {
        let cleared = expectation(description: "All selected stores finished clearing")
        let observer = result.sink { cleared.fulfill() }
        defer { observer.cancel() }
        await fulfillment(of: [cleared], timeout: 10)
    }

    func testTwoApplicationsCannotClearEachOthersResponses() async throws {
        _ = NSApplication.shared
        let a = isolatedWindows(), b = isolatedWindows()
        let left = try XCTUnwrap(a.proxy.sessions.session.configuration.urlCache)
        let right = try XCTUnwrap(b.proxy.sessions.session.configuration.urlCache)
        guard left !== right else { return XCTFail("Independent applications returned one response cache") }
        let url = try XCTUnwrap(URL(string: "https://fixture.invalid/response"))
        let request = URLRequest(url: url)
        func store(_ byte: UInt8, in cache: URLCache) {
            let response = URLResponse(url: url, mimeType: "text/plain", expectedContentLength: 1, textEncodingName: nil)
            let entry = CachedURLResponse(response: response, data: Data([byte]), userInfo: nil, storagePolicy: .allowedInMemoryOnly)
            cache.storeCachedResponse(entry, for: request)
        }
        store(1, in: left)
        store(2, in: right)
        XCTAssertEqual(left.cachedResponse(for: request)?.data, Data([1]))
        XCTAssertEqual(right.cachedResponse(for: request)?.data, Data([2]))
        let browser = a.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let cleared = browser.clearCache()
        await waitForClear(cleared)
        XCTAssertNil(left.cachedResponse(for: request))
        XCTAssertEqual(right.cachedResponse(for: request)?.data, Data([2]))
        // A second subscriber must not start a second clear.
        store(3, in: left)
        await waitForClear(cleared)
        XCTAssertEqual(left.cachedResponse(for: request)?.data, Data([3]))
    }

    func testCacheKeepsCookiesAndSignOutOnlyClearsTheSpecifiedStores() async throws {
        let removal = isolatedWindows().pageServices.sessions.removal
        let first = WKWebsiteDataStore.nonPersistent()
        let second = WKWebsiteDataStore.nonPersistent()
        let unrelated = WKWebsiteDataStore.nonPersistent()
        func names(_ store: WKWebsiteDataStore) async -> [String] {
            await store.httpCookieStore.allCookies().map(\.name)
        }
        for store in [first, second, unrelated] {
            let cookie = try XCTUnwrap(HTTPCookie(properties: [
                .name: "fixture", .domain: "site.invalid", .path: "/", .value: "test"
            ]))
            await store.httpCookieStore.setCookie(cookie)
            let initial = await names(store)
            XCTAssertEqual(initial, ["fixture"])
        }
        await waitForClear(removal.clear(.cache, in: [first, second]))
        let kept = await names(first)
        XCTAssertEqual(kept, ["fixture"])
        let done = removal.clear(.sites, in: [first, second])
        let early = done.sink { XCTFail("A cancelled observer must not receive completion") }
        early.cancel()
        await waitForClear(done)
        let after = await names(first)
        let other = await names(second)
        let untouched = await names(unrelated)
        XCTAssertTrue(after.isEmpty)
        XCTAssertTrue(other.isEmpty)
        XCTAssertEqual(untouched, ["fixture"])
    }
}
