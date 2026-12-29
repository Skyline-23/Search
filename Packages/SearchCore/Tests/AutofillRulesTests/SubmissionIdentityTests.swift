import AutofillRules
import Foundation
import XCTest

final class SubmissionIdentityTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 200)
    private let page = URL(string: "https://www.site.example/login")!
    private func site(_ host: String) -> String { host.split(separator: ".").suffix(2).joined(separator: ".") }

    private func submit(_ url: URL, _ user: String = "", change: Bool = false,
                        new: Bool = false, after interval: TimeInterval = 1) throws -> SubmissionIdentity {
        let step = try XCTUnwrap(PreviousName("person", on: page, at: time, siteOf: site))
        return try XCTUnwrap(SubmissionIdentity(page: url, user: user, previous: step,
                                               updateOnly: change, newPassword: new,
                                               at: time.addingTimeInterval(interval), siteOf: site))
    }

    func testPreviousNameIsForSiteMatchingButOnlyTheSameOriginMayWrite() throws {
        let same = try submit(page)
        XCTAssertEqual(same.host, "site.example")
        XCTAssertEqual(same.name, "person")
        XCTAssertEqual(same.appleOrigin, "https://www.site.example")
        for other in ["https://id.site.example", "https://www.site.example:8080"] {
            let result = try submit(XCTUnwrap(URL(string: other)))
            XCTAssertEqual(result.name, "person")
            XCTAssertNil(result.appleOrigin)
        }
        let unrelated = try submit(XCTUnwrap(URL(string: "https://two.example")))
        XCTAssertEqual(unrelated.name, "")
        XCTAssertNil(unrelated.appleOrigin)
        XCTAssertEqual(try submit(page, after: 299.9).name, "person")
        XCTAssertEqual(try submit(page, after: 300).name, "")
        XCTAssertNil(try submit(page, after: 300).appleOrigin)
    }

    func testChangeOnlyUsesThisFormAndNamelessSignupPreservesVaultChoice() throws {
        let change = try submit(page, change: true, new: true)
        XCTAssertTrue(change.asksName)
        XCTAssertEqual(change.name, "")
        let signup = try submit(page, new: true)
        XCTAssertTrue(signup.asksName)
        XCTAssertEqual(signup.name, "person")
        XCTAssertTrue(try submit(page, "  \n", new: true).asksName)
        let explicit = try submit(page, "chosen", change: true, new: true)
        XCTAssertEqual(explicit.name, "chosen")
        XCTAssertFalse(explicit.asksName)
        XCTAssertEqual(explicit.appleOrigin, "https://www.site.example")
    }

    func testInvalidStepsAndInsecureOriginsCannotSupplyAnAppleSave() throws {
        XCTAssertNil(PreviousName("", on: page, at: time, siteOf: site))
        XCTAssertNil(PreviousName(String(repeating: "x", count: 257), on: page, at: time, siteOf: site))
        let http = try submit(XCTUnwrap(URL(string: "http://www.site.example")), "chosen")
        XCTAssertTrue(http.cleartext)
        XCTAssertNil(http.appleOrigin)
        XCTAssertNil(SubmissionIdentity(page: nil, user: "user", previous: nil, updateOnly: false,
                                        newPassword: false, at: time, siteOf: site))
    }
}
