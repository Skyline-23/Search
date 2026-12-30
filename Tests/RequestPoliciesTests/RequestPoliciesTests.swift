import Combine
import Foundation
@testable import RequestPolicies
import XCTest

/// Use suspended tasks. No check sends a request, consults a keychain or
/// requires a network connection.
@MainActor
final class RequestPoliciesTests: XCTestCase {
    private func redirect(
        _ delegate: any URLSessionTaskDelegate,
        to address: String,
        headers: [String: String] = [:]
    ) async throws -> URLRequest? {
        let selector = NSSelectorFromString("URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:")
        guard delegate.responds(to: selector) else {
            XCTFail("The URLSession redirect selector is missing")
            return nil
        }
        let start = try XCTUnwrap(URL(string: "https://books.test/start"))
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: start)
        let response = try XCTUnwrap(HTTPURLResponse(url: start, statusCode: 302, httpVersion: nil, headerFields: nil))
        var request = URLRequest(url: try XCTUnwrap(URL(string: address)))
        request.allHTTPHeaderFields = headers
        // Exercise the optional Objective-C entry point Foundation calls.
        return await withCheckedContinuation { result in
            delegate.urlSession?(session, task: task, willPerformHTTPRedirection: response, newRequest: request) {
                result.resume(returning: $0)
            }
        }
    }

    func testSubscriptionRedirectsApplyTheSameRulesAsSettings() async throws {
        let delegate = FilterSubscription.Limit()
        let allowed = try await redirect(delegate, to: "https://cdn.test/rules")
        XCTAssertEqual(allowed?.url?.absoluteString, "https://cdn.test/rules")
        for address in ["http://cdn.test/list", "file:///tmp/list", "https://username@cdn.test/list"] {
            let rejected = try await redirect(delegate, to: address)
            XCTAssertNil(rejected, address)
        }
    }

    func testSubscriptionLimitBelongsToOneRequest() throws {
        let first = FilterSubscription.Limit()
        let second = FilterSubscription.Limit()
        let session = URLSession(configuration: FilterSubscription.configuration())
        defer { session.invalidateAndCancel() }
        let url = try XCTUnwrap(URL(string: "https://books.test/filters"))
        let task = session.downloadTask(with: url)
        let limit = Int64(FilterSubscription.sizeLimit)
        first.urlSession(session, downloadTask: task, didWriteData: 1, totalBytesWritten: limit,
                         totalBytesExpectedToWrite: NSURLSessionTransferSizeUnknown)
        XCTAssertFalse(first.exceededLimit)
        first.urlSession(session, downloadTask: task, didWriteData: 1, totalBytesWritten: limit + 1,
                         totalBytesExpectedToWrite: NSURLSessionTransferSizeUnknown)
        XCTAssertTrue(first.exceededLimit)
        XCTAssertFalse(second.exceededLimit)
        second.urlSession(session, downloadTask: session.downloadTask(with: url), didWriteData: 1,
                          totalBytesWritten: 1, totalBytesExpectedToWrite: limit + 1)
        XCTAssertTrue(second.exceededLimit)
    }

    func testSubscriptionConfigurationIsFreshForEachProxy() {
        let first = FilterSubscription.configuration()
        let second = FilterSubscription.configuration()
        first.timeoutIntervalForRequest = 1
        XCTAssertEqual(second.timeoutIntervalForRequest, 15)
        XCTAssertEqual(second.timeoutIntervalForResource, 60)
        XCTAssertNil(second.urlCredentialStorage)
        XCTAssertFalse(second.httpShouldSetCookies)
    }

    func testDescriptionRedirectsNeedBothHTTPSAndTheSameSite() async throws {
        let delegate = SameSiteRedirects(host: "books.test", isSuffix: nil)
        let local = try await redirect(delegate, to: "https://books.test/moved")
        let plain = try await redirect(delegate, to: "http://books.test/moved")
        let remote = try await redirect(delegate, to: "https://other.test/moved")
        XCTAssertEqual(local?.url?.path, "/moved")
        XCTAssertNil(plain)
        XCTAssertNil(remote)
    }

    func testOnlyTheExplicitSuffixPolicyCanWidenDescriptionRedirects() async throws {
        let exact = SameSiteRedirects(host: "books.test", isSuffix: nil)
        let listed = SameSiteRedirects(host: "books.test", isSuffix: { $0 == "test" })
        let subdomain = "https://search.books.test/template"
        let denied = try await redirect(exact, to: subdomain)
        let allowed = try await redirect(listed, to: subdomain)
        XCTAssertNil(denied)
        XCTAssertEqual(allowed?.url?.absoluteString, subdomain)
    }

    func testProviderKeysAndTypedSuggestionsDoNotFollowEvenASameHostRedirect() async throws {
        for address in ["https://books.test/next", "https://other.test/next"] {
            let provider = try await redirect(ProviderRequests(), to: address)
            let suggestion = try await redirect(SuggestionRequests(), to: address)
            XCTAssertNil(provider)
            XCTAssertNil(suggestion)
        }
    }

    private final class Sender: NSObject, URLAuthenticationChallengeSender {
        func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
        func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
        func cancel(_ challenge: URLAuthenticationChallenge) {}
    }

    func testSuggestionsAcceptOnlyTheSystemEvaluationOfServerTrust() async throws {
        let delegate = SuggestionRequests()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let selector = NSSelectorFromString("URLSession:task:didReceiveChallenge:completionHandler:")
        XCTAssertTrue(delegate.responds(to: selector))
        let task = session.dataTask(with: try XCTUnwrap(URL(string: "https://books.test/suggest")))
        for method in [NSURLAuthenticationMethodServerTrust, NSURLAuthenticationMethodHTTPBasic] {
            let space = URLProtectionSpace(host: "books.test", port: 443, protocol: "https",
                                           realm: nil, authenticationMethod: method)
            let challenge = URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil,
                                                       previousFailureCount: 0, failureResponse: nil, error: nil,
                                                       sender: Sender())
            let (disposition, credential) = await delegate.urlSession(session, task: task, didReceive: challenge)
            let trust = method == NSURLAuthenticationMethodServerTrust
            XCTAssertEqual(disposition, trust ? .performDefaultHandling : .cancelAuthenticationChallenge)
            XCTAssertNil(credential)
        }
    }

    func testPackageRedirectsKeepOrdinaryHeadersAndStripCredentials() async throws {
        let delegate = DevToolsRedirects()
        for address in ["https://other.test/next", "http://books.test/next"] {
            let headers = ["Authorization": "test", "Cookie": "item=test", "Accept": "text/plain"]
            let next = try await redirect(delegate, to: address, headers: headers)
            XCTAssertEqual(next?.value(forHTTPHeaderField: "Accept"), "text/plain")
            XCTAssertNil(next?.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(next?.value(forHTTPHeaderField: "Cookie"))
        }
        let file = try await redirect(delegate, to: "file:///example")
        XCTAssertNil(file)
    }

    func testPortalObservationBelongsToOneProbe() async throws {
        let first = PortalRequests(tracksRedirects: true)
        let other = PortalRequests(tracksRedirects: true)
        let disabled = PortalRequests(tracksRedirects: false)
        let onSite = try await redirect(first, to: "https://books.test/local")
        XCTAssertEqual(onSite?.url?.path, "/local")
        XCTAssertNil(first.redirect)
        let portal = "https://gateway.test/signin"
        let next = try await redirect(first, to: portal)
        let ignored = try await redirect(disabled, to: portal)
        XCTAssertNil(next)
        XCTAssertNil(ignored)
        XCTAssertEqual(first.redirect?.absoluteString, portal)
        XCTAssertNil(disabled.redirect)
        XCTAssertNil(other.redirect)
    }

    func testEngineCanFollowItsCDNOnlyOverHTTPS() async throws {
        let transfer = EngineDownloadRequests(size: 100)
        let secure = try await redirect(transfer, to: "https://cdn.test/engine")
        let insecure = try await redirect(transfer, to: "http://cdn.test/engine")
        XCTAssertEqual(secure?.url?.host, "cdn.test")
        XCTAssertNil(insecure)
    }

    func testOnlyTheActiveDownloadReceivesItsProgress() async throws {
        let one = EngineDownloadRequests(size: 100), two = EngineDownloadRequests(size: 100)
        var received: [Double] = [], unrelated: [Double] = []
        let first = one.progress.sink { received.append($0) }
        let second = two.progress.sink { unrelated.append($0) }
        defer { first.cancel(); second.cancel() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: try XCTUnwrap(URL(string: "https://cdn.test/engine")))
        one.urlSession(session, downloadTask: task, didWriteData: 25, totalBytesWritten: 25, totalBytesExpectedToWrite: 100)
        for _ in 0..<100 where received.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(received, [0.25])
        XCTAssertTrue(unrelated.isEmpty)
    }
}
