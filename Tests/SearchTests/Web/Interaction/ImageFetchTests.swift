import Foundation
import XCTest
@testable import Search

final class ImageFetchTests: XCTestCase {
    private static func read(_ path: String, limit: Int = 4) async -> Data? {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PictureSource.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return await ImageFetch.read(URL(string: "https://image.invalid/" + path)!, limit: limit, over: session)
    }

    func testStreamingLimitIncludesTheLastByteAndRejectsPartialFiles() async {
        let exact = await Self.read("chunks")
        XCTAssertEqual(exact, Data([1, 2, 3, 4]))
        for path in ["oversize", "declared", "refused", "empty", "interrupted"] {
            let received = await Self.read(path)
            XCTAssertNil(received, path)
        }
    }

    func testCancellingOneRequestDoesNotDiscardTheNextImage() async {
        let pending = Task { await Self.read("pending") }
        try? await Task.sleep(for: .milliseconds(20))
        pending.cancel()
        let first = await pending.value
        XCTAssertNil(first)
        let second = await Self.read("chunks")
        XCTAssertEqual(second, Data([1, 2, 3, 4]))
    }
}

/// All behaviour belongs to the individual request, even when suites overlap.
private final class PictureSource: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "image.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let path = url.lastPathComponent
        let status = path == "refused" ? 403 : 200
        let headers = path == "declared" ? ["Content-Length": "5"] : [:]
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if path != "empty" { client?.urlProtocol(self, didLoad: Data([1, 2])) }
        if path == "pending" { return }
        if path == "interrupted" {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        if path != "empty" { client?.urlProtocol(self, didLoad: Data([3, 4])) }
        if path == "oversize" { client?.urlProtocol(self, didLoad: Data([5])) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
