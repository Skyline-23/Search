import Foundation
import XCTest
@testable import Search

@MainActor
final class PageFormSessionTests: XCTestCase {
    private enum ExactHost: FormSite {
        static func domain(_ host: String) -> String { host }
    }

    private let now = Date(timeIntervalSince1970: 100)
    private let page = URL(string: "https://site.example/login")!

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func submit(_ name: String, in form: PageFormSession) throws -> UUID {
        form.submit(on: page, user: name, password: "fixture", updateOnly: false, newPassword: false, at: now)
        return try XCTUnwrap(form.current(at: now))
    }

    func testEqualTimestampsDoNotLetTheFirstReplyConsumeTheSecondSubmission() throws {
        let form = PageFormSession(sites: ExactHost.self)
        let first = try submit("first", in: form)
        let second = try submit("second", in: form)
        XCTAssertNotEqual(first, second)
        XCTAssertNil(form.result(for: first, hasPassword: false, at: now))
        XCTAssertNil(form.result(for: second, hasPassword: true, at: now))
        let offer = try XCTUnwrap(form.result(for: second, hasPassword: false, at: now))
        XCTAssertEqual(offer.login.user, "second")
        XCTAssertEqual(offer.appleOrigin, "https://site.example")
        XCTAssertNil(form.result(for: second, hasPassword: false, at: now))
    }

    func testAbandonedOrExpiredRequestsCannotOfferAnAccount() throws {
        let form = PageFormSession(sites: ExactHost.self)
        let old = try submit("one", in: form)
        form.discard()
        XCTAssertNil(form.result(for: old, hasPassword: false, at: now))
        let late = try submit("two", in: form)
        XCTAssertEqual(form.current(at: now.addingTimeInterval(44.9)), late)
        XCTAssertNil(form.result(for: late, hasPassword: false, at: now.addingTimeInterval(45)))
        XCTAssertNil(form.current(at: now))
    }

    func testUnknownPageResultLeavesTheSystemProviderOutAndClearsThePreviousStep() throws {
        let form = PageFormSession(sites: ExactHost.self)
        let other = PageFormSession(sites: ExactHost.self)
        form.remember("prior", on: page, at: now)
        XCTAssertNil(other.name(on: page, at: now))
        let id = try submit("", in: form)
        let offer = try XCTUnwrap(form.result(for: id, hasPassword: nil, at: now))
        XCTAssertEqual(offer.login.user, "prior")
        XCTAssertNil(offer.appleOrigin)
        XCTAssertNil(form.name(on: page, at: now))
    }

    func testTabCreatesNoSubmissionStateUntilNeededAndDropsItOnClose() throws {
        let tab = Tab(services: isolatedWindows().pageServices, shy: true)
        tab.restore(url: page, title: "fixture")
        XCTAssertNil(tab.givenName())
        XCTAssertNil(tab.currentForm)
        tab.sentSignIn(user: "local", password: "fixture")
        let form = try XCTUnwrap(tab.currentForm)
        let id = try XCTUnwrap(form.current())
        tab.close()
        XCTAssertNil(form.result(for: id, hasPassword: false))
    }
}
