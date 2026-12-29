import Foundation
import TabPolicy
import XCTest

final class DNSRetryPolicyTests: XCTestCase {
    private let site = URL(string: "https://example.org/")!

    func testBacksOffOneThreeEightThenStops() {
        XCTAssertEqual(DNSRetryPolicy.delays, [1, 3, 8])
        XCTAssertEqual(DNSRetryPolicy.delay(after: 0), 1)
        XCTAssertEqual(DNSRetryPolicy.delay(after: 1), 3)
        XCTAssertEqual(DNSRetryPolicy.delay(after: 2), 8)
        XCTAssertNil(DNSRetryPolicy.delay(after: 3))
        XCTAssertNil(DNSRetryPolicy.delay(after: 10))
    }

    func testOnlyLookupFailuresCount() {
        XCTAssertTrue(DNSRetryPolicy.isLookupFailure(NSURLErrorCannotFindHost))
        XCTAssertTrue(DNSRetryPolicy.isLookupFailure(NSURLErrorDNSLookupFailed))
        XCTAssertFalse(DNSRetryPolicy.isLookupFailure(NSURLErrorTimedOut))
        XCTAssertFalse(DNSRetryPolicy.isLookupFailure(NSURLErrorCannotConnectToHost))
        XCTAssertFalse(DNSRetryPolicy.isLookupFailure(NSURLErrorCancelled))
    }

    func testAPlainGetOfAWebAddressIsRetried() {
        XCTAssertTrue(DNSRetryPolicy.mayRetry(site, method: "GET", form: false, guessed: false, known: false))
        XCTAssertTrue(DNSRetryPolicy.mayRetry(site, method: nil, form: false, guessed: false, known: false))
        XCTAssertTrue(DNSRetryPolicy.mayRetry(URL(string: "http://a.b.example.org/x?y")!, method: "get", form: false, guessed: false, known: false))
    }

    func testPostAndFormsAreNeverRetried() {
        XCTAssertFalse(DNSRetryPolicy.mayRetry(site, method: "POST", form: false, guessed: false, known: true))
        XCTAssertFalse(DNSRetryPolicy.mayRetry(site, method: "PUT", form: false, guessed: false, known: true))
        // A GET form sent, or sent again, is still a form.
        XCTAssertFalse(DNSRetryPolicy.mayRetry(site, method: "GET", form: true, guessed: false, known: true))
    }

    func testTyposAndNamesWithNoDotAreNotRetried() {
        // No dot: never a site the field takes, a machine's name on some network.
        XCTAssertFalse(DNSRetryPolicy.mayRetry(URL(string: "http://intranet/")!, method: "GET", form: false, guessed: false, known: true))
        XCTAssertFalse(DNSRetryPolicy.mayRetry(URL(string: "http://intranet./")!, method: "GET", form: false, guessed: false, known: true))
        // Typed with no scheme to a site never visited: a typo, most likely.
        XCTAssertFalse(DNSRetryPolicy.mayRetry(URL(string: "https://gogle.cmo/")!, method: "GET", form: false, guessed: true, known: false))
        // The same guess at a site you've been to is worth another go.
        XCTAssertTrue(DNSRetryPolicy.mayRetry(site, method: "GET", form: false, guessed: true, known: true))
        // Not the web.
        XCTAssertFalse(DNSRetryPolicy.mayRetry(URL(string: "ftp://files.example.com/")!, method: "GET", form: false, guessed: false, known: true))
    }

    func testWhichFailuresAreTriedAgain() {
        XCTAssertEqual(DNSRetryPolicy.reason(NSURLErrorCannotFindHost), .lookup)
        XCTAssertEqual(DNSRetryPolicy.reason(NSURLErrorNetworkConnectionLost), .lost)
        XCTAssertEqual(DNSRetryPolicy.reason(NSURLErrorNotConnectedToInternet), .offline)
        for code in [NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorSecureConnectionFailed, NSURLErrorCancelled] {
            XCTAssertNil(DNSRetryPolicy.reason(code))
        }
    }
}
