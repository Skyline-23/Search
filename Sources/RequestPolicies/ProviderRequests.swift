import Foundation

/// Provider requests may carry a key. Even a same-host redirect is refused.
package final class ProviderRequests: NSObject, URLSessionTaskDelegate, Sendable {
    package override init() { super.init() }

    package func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
