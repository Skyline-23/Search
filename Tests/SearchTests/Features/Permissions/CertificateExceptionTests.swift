import AppKit
import Security
@testable import SitePermissions
import XCTest
@testable import Search

/// "Continue Anyway" on a site with a bad certificate trusts that
/// certificate, for this launch, not the site: a different bad certificate
/// on the same name asks again (#1377).
@MainActor
final class CertificateExceptionTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    // Two self-signed certificates for the same name, bad.test.
    private static let a = "MIIC5jCCAc6gAwIBAgIUbuxM26bvdL39hvj7S2X7U7iMtpMwDQYJKoZIhvcNAQELBQAwEzERMA8GA1UEAwwIYmFkLnRlc3QwHhcNMjYxMTIyMTcyNzE3WhcNMzYxMTE5MTcyNzE3WjATMREwDwYDVQQDDAhiYWQudGVzdDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAK1G8j+VgqiywQ1fe+uPh9Xh13gm9WbSDg7OfUmhEvynvPz4+Nm6JKiuxdaZThYX4S7BzVxgrDHdC9d9yPqWXwzqrLS4Dlr8dyFrGD7AKHAkfn6aesXpmUtsn0o0zSrgGZ+XS4eFV/Uk3jGnH9PGQ9zmigExKhlkiGZqbJkwBFE2XcpQ3ftOnVSy5NvzHaA9pCWchd7X5+9gmmOqpY1lzTCPkyIdKWXWrzQHGIsmoVtBJl14KInmGuO9Etxw9jo1zGLnr6aFE4/6HVx0zj8iTvv3/XQj+HUR3NePoB5JOA3DFTVxUYDlaPASuyiKN6iz62oQnMrT81Bkt+B9ikb73RMCAwEAAaMyMDAwHQYDVR0OBBYEFMQucsvD/17FWXsCdRjzdnOqQbj2MA8GA1UdEwEB/wQFMAMBAf8wDQYJKoZIhvcNAQELBQADggEBAIh5TC9xgzjG48zl9hKEUj+vdF6U4vW6qcS8Xhcfd04hxyFQXm1FEKP6xSio7nBQ0GT1yKElxLOlh4anIkke6YQLq513sOFXw7jkKfu4EHvT9I+vBXZ5xhgaqnLPQWCfgKhHfrpTDX5RXNfsv5NSNF+Z5QEmCqKJHhzEpo9Hft/aRDFmgx+YQFcTVQb7rl/tFcdJM1D4Z1wBDhJMrvvo1nT5jDGXU6pec2VmkF6RK1B8Vrsa+mo0/OGbOCaBFhCNHxn8SeHv67cCmvvRkMZNDW+wB0b9yTgAzvByTkZrNISimKFZBG/+z3RKPApeNB3u+0VKIO0bC/+x1hjZSK9yFEU="
    private static let b = "MIIC5jCCAc6gAwIBAgIUSCSIb4fctgr82TqPQ//FFXayNUQwDQYJKoZIhvcNAQELBQAwEzERMA8GA1UEAwwIYmFkLnRlc3QwHhcNMjYxMTIyMTcyNzE3WhcNMzYxMTE5MTcyNzE3WjATMREwDwYDVQQDDAhiYWQudGVzdDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAIym0KJT4032T95Nd3PZVjZQ86fTcjbEW/fC2GFd0cZQXFj/EJYpezZ8rt5hh+U/1LPahfTDgTaPdUBN8WDZkOuUjVArOBXDJ/P+nt3E8Y092Ce1cYFLQ5//7cV4IC7ZA7j+N9J1HY0sW06+jB71gjsx+pugZyoL665OPXZkfNjxPw5q8aMdudATiOVpNEwGgeIZ/imu6fKxsiS3LdNPCTXq34LtpJUY12pnW+vWSWiiymDoxYkYQCmxyfVjlU9ujNQDfrlJZAti0/4DLiyhsqaGZLKmcSZWx+ulIBKoptlBGvUDK+jPkLdtPQ1t5frotCR5kJNVkFLpDIegq7d7jkkCAwEAAaMyMDAwHQYDVR0OBBYEFMVIvOqiyh5o2ty0j7BJ+dEBTyMgMA8GA1UdEwEB/wQFMAMBAf8wDQYJKoZIhvcNAQELBQADggEBADfa1SZEE+6W85LyX9ZtJcIQbWpqyLbhEglL9k+ZirSEhxdws+xwhq9CW+xRdBxhrqI5wKYNBGDw1j+Z+Wkv5SxMIKSogaXQ7pde3715q8vj0n1SvuH3YjI+5fY1sfhgPsakdSAI4zB9qAvjXzVAJNMHhKp+I0dRHNHpJv721jJyZPX6obABMCaotYEPA69ckUII59hWplGIp6Ex6EkuMOuD5srKRA4F1VfiBYW6PzVBJ70CcEaHDxuwklt5Yz8+StrL8hcQtNUyB0sY8bywlpijcza7PwBT0XoysdD3KY7FeUesnL10SO5IQu22OW4cgYxunMQty9d45Ltol5y7fOw="

    private func trust(_ base64: String) throws -> SecTrust {
        let der = try XCTUnwrap(Data(base64Encoded: base64))
        let cert = try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData))
        var trust: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(cert, SecPolicyCreateSSL(true, "bad.test" as CFString), &trust), errSecSuccess)
        return try XCTUnwrap(trust)
    }

    func testTheMacRejectsAnUntrustedSiteCertificateForDisplay() async throws {
        let server = try trust(Self.a)
        XCTAssertEqual(SecTrustSetNetworkFetchAllowed(server, false), errSecSuccess)
        let trusted = await MacSiteCertificates().isTrusted(server)
        XCTAssertFalse(trusted)
    }

    func testSiteCertificateDetailsAreConfinedToOneApplication() async throws {
        _ = NSApplication.shared
        let left = isolatedWindows(), right = isolatedWindows()
        let browser = left.makeWindow(record: WindowRecord())
        let next = left.makeWindow(record: WindowRecord())
        let other = right.makeWindow(record: WindowRecord())
        let first = try XCTUnwrap(browser.webPermissions.siteCertificates as? TestSiteCertificates)
        let second = try XCTUnwrap(other.webPermissions.siteCertificates as? TestSiteCertificates)
        let same = try XCTUnwrap(next.webPermissions.siteCertificates as? TestSiteCertificates)
        XCTAssertTrue(first === same)
        let server = try trust(Self.a)
        let sheet = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        first.trusted = true
        browser.webPermissions.siteCertificates.show(server, in: sheet)
        let here = await next.webPermissions.siteCertificates.isTrusted(server)
        let there = await other.webPermissions.siteCertificates.isTrusted(server)
        XCTAssertTrue(here)
        XCTAssertFalse(there)
        XCTAssertTrue(first.presentedIn === sheet)
        XCTAssertNil(second.presentedIn)
    }

    func testContinueAnywayCoversOnlyTheCertificateShown() throws {
        let answers = TrustAnswers()
        let a = try trust(Self.a), b = try trust(Self.b)
        XCTAssertFalse(SecTrustEvaluateWithError(a, nil), "a bad certificate: the question is asked")

        // Continue Anyway on A.
        answers.excused.insert(TrustAnswers.excuse("bad.test", a))
        XCTAssertTrue(answers.excused.contains(TrustAnswers.excuse("bad.test", try trust(Self.a))), "A again: not asked again this launch")
        XCTAssertFalse(answers.excused.contains(TrustAnswers.excuse("bad.test", b)), "another bad certificate on the same name: asked again")
        XCTAssertFalse(answers.excused.contains(TrustAnswers.excuse("other.test", a)), "A on another name: asked again")
        XCTAssertFalse(answers.excused.contains("bad.test"), "the name alone is never what is trusted")
    }

    private struct Example: ServerTrustSource {
        let host = "bad.test"
        let leaf: SecCertificate

        var serverTrust: SecTrust? {
            var result: SecTrust?
            let status = SecTrustCreateWithCertificates(leaf, SecPolicyCreateSSL(true, host as CFString), &result)
            return status == errSecSuccess ? result : nil
        }
    }

    /// A site's certificate is checked away from the main thread, which the
    /// check can hold up while it waits on the network (idea 1456), and the
    /// answer comes back on the main thread.
    func testCertificateCheckedOffTheMainThread() async throws {
        let answers = TrustAnswers()
        let a = try trust(Self.a), b = try trust(Self.b)
        let left = Example(leaf: try XCTUnwrap((SecTrustCopyCertificateChain(a) as? [SecCertificate])?.first))
        let right = Example(leaf: try XCTUnwrap((SecTrustCopyCertificateChain(b) as? [SecCertificate])?.first))
        async let first = answers.evaluate(left)
        async let second = answers.evaluate(right)
        let checks = await [first, second]
        XCTAssertTrue(Thread.isMainThread)
        XCTAssertTrue(checks.allSatisfy { !$0.ranOnMain })
        XCTAssertEqual(checks.compactMap { $0.rejection?.excuse },
                       [TrustAnswers.excuse("bad.test", a), TrustAnswers.excuse("bad.test", b)])
    }

    func testContinuingPastAWarningDoesNotAuthorizeAMessageCode() async throws {
        let server = try trust(Self.a)
        let excuse = TrustAnswers.excuse("bad.test", server)
        let answers = TrustAnswers()
        answers.excused.insert(excuse)
        let trusted = await MessageCodeTarget.trusts(server, host: "bad.test")
        XCTAssertFalse(trusted)
    }
}
