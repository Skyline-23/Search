import Foundation
import XCTest
@testable import DevToolsFull

@MainActor
final class DeveloperResourceRedirectTests: XCTestCase {
    func testTheRuntimeSelectorAppliesTheOriginAndStripsCredentials() async throws {
        let origin = "https://source.test"
        let delegate: any URLSessionTaskDelegate = DeveloperResourceRequest.Redirects(origin: origin)
        let selector = NSSelectorFromString("URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:")
        guard delegate.responds(to: selector) else { return XCTFail("Missing URLSession redirect method") }
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = try XCTUnwrap(URL(string: origin + "/app.js"))
        let task = session.dataTask(with: url) // Deliberately never resumed.
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil))

        for destination in [origin + "/map", "https://other.test/map", "http://source.test/map", "file:///map"] {
            var request = URLRequest(url: try XCTUnwrap(URL(string: destination)))
            request.setValue("fixture", forHTTPHeaderField: "Cookie")
            request.setValue("fixture", forHTTPHeaderField: "Authorization")
            let outcome: URLRequest? = await withCheckedContinuation { reply in
                delegate.urlSession?(session, task: task, willPerformHTTPRedirection: response, newRequest: request) {
                    reply.resume(returning: $0)
                }
            }
            if destination == origin + "/map" {
                let forwarded = try XCTUnwrap(outcome)
                XCTAssertEqual(forwarded.url, request.url)
                XCTAssertFalse(forwarded.httpShouldHandleCookies)
                XCTAssertNil(forwarded.value(forHTTPHeaderField: "Cookie"))
                XCTAssertNil(forwarded.value(forHTTPHeaderField: "Authorization"))
            } else {
                XCTAssertNil(outcome, destination)
            }
        }
    }
}
