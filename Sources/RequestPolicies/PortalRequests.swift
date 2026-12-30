import Foundation
import Security
import os

/// One captive portal check. Record cross-host redirects without following
/// them. TLS trust decisions remain with the system.
package final class PortalRequests: NSObject, URLSessionTaskDelegate, Sendable {
    private struct Observation: Sendable {
        var redirect: URL?
        var untrusted = false
    }

    private let observation = OSAllocatedUnfairLock(initialState: Observation())
    private let tracksRedirects: Bool

    package init(tracksRedirects: Bool) {
        self.tracksRedirects = tracksRedirects
    }

    package var redirect: URL? { observation.withLock { $0.redirect } }
    package var untrusted: Bool { observation.withLock { $0.untrusted } }

    package func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard tracksRedirects else { return nil }
        // To the same name (http to https, say) is the site's own tidying:
        // followed. To anywhere else is a network sending you to sign in:
        // noted, and not followed.
        let from = task.originalRequest?.url?.host?.lowercased()
        if let to = request.url, let host = to.host?.lowercased(), host == from {
            return request
        }
        if let to = request.url { observation.withLock { $0.redirect = to } }
        return nil
    }

    package func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        if !SecTrustEvaluateWithError(trust, nil) { observation.withLock { $0.untrusted = true } }
        // Default handling still refuses it: nothing is ever sent to it.
        return (.performDefaultHandling, nil)
    }
}
