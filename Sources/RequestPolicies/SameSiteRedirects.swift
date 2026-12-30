import Foundation
import URLRules

/// A description's fetch, redirected only within the site it was asked of.
package final class SameSiteRedirects: NSObject, URLSessionTaskDelegate {
    private let host: String
    private let isSuffix: (@Sendable (String) -> Bool)?

    package init(host: String, isSuffix: (@Sendable (String) -> Bool)?) {
        self.host = host
        self.isSuffix = isSuffix
    }

    package func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let next = request.url, next.scheme == "https",
              OpenSearch.sameSite(next.absoluteString, host, isSuffix: isSuffix) else { return nil }
        return request
    }
}
