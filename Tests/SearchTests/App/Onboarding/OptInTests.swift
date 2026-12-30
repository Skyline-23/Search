import Combine
import SwiftUI
import XCTest
@testable import Search

/// News by email (OptIn.swift): what is remembered, when the card offers the
/// field, and that a press sends the email, the source and the build, and
/// nothing else. A settings suite of its own, offscreen views, and
/// requests answered by a stand-in for the site.
@MainActor
final class OptInTests: XCTestCase {
    private var store: UserDefaults!
    private var seen = [Site.Seen]()
    private let suite = "com.officecommun.search.optin-tests-\(UUID().uuidString)"

    override func setUp() async throws {
        try await super.setUp()
        TestWorld.enter()
        store = UserDefaults(suiteName: suite)
        store.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        store.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    // MARK: - flags

    func testOfferedUntilAnEmailIsGiven() {
        XCTAssertTrue(OptIn.offered(store), "nothing given: offered")
        XCTAssertFalse(OptIn.joined(store))
        XCTAssertFalse(OptIn.askedBeta(store))
    }

    func testCardOffersTheIPhoneBlockOncePerPersonNotPerVersion() {
        // Nothing stored: the first card offers it.
        XCTAssertTrue(OptIn.cardOffers(store))
        // Shown on that card and closed without an email: the next
        // version's card leaves it out, though the field itself (Settings,
        // the old `offered`) is still there.
        OptIn.markShown(store)
        XCTAssertFalse(OptIn.cardOffers(store), "not again after an update")
        XCTAssertTrue(OptIn.offered(store), "the old reading is unchanged")
        XCTAssertFalse(OptIn.joined(store))
    }

    func testCardLeavesTheBlockOutAfterAnyNoOrAsk() {
        OptIn.remember(.iPhoneBeta, in: store)
        XCTAssertFalse(OptIn.cardOffers(store), "the iPhone beta was asked for elsewhere")
        store.removePersistentDomain(forName: suite)
        IPhoneAsk.dismiss(store)
        XCTAssertFalse(OptIn.cardOffers(store), "Not now on an iPhone line")
        store.removePersistentDomain(forName: suite)
        OptIn.remember(.news(iPhoneBeta: false), in: store)
        XCTAssertFalse(OptIn.cardOffers(store), "an email was given (the old key)")
    }

    func testCardSeenBeforeTheFixCountsAsShown() throws {
        // Someone who saw a card with the block (1.0.18 or later) and
        // closed it, before the shown key existed: the next update's card
        // leaves it out.
        let prefs = isolatedPreferences(store: store)
        prefs.updateNote = true
        store.set("1.0.24", forKey: "whatsnew.seen")
        XCTAssertTrue(WhatsNew.due(prefs: prefs, welcoming: false, store: store, release: .init(version: "9.9.9"), testing: false))
        XCTAssertFalse(OptIn.cardOffers(store))
        // Coming from before the block was on any card: offered once.
        store.removePersistentDomain(forName: suite)
        store.set("1.0.17", forKey: "whatsnew.seen")
        XCTAssertTrue(WhatsNew.due(prefs: prefs, welcoming: false, store: store, release: .init(version: "9.9.9"), testing: false))
        XCTAssertTrue(OptIn.cardOffers(store))
    }

    func testCardAndWelcomeMarkItShown() async throws {
        _ = NSApplication.shared
        let card = isolatedWindows()
        let welcome = isolatedWindows()
        let untouched = isolatedWindows()
        let release = try XCTUnwrap(WhatsNew.releases.first)
        XCTAssertTrue(OptIn.cardOffers(card.preferences.store))
        XCTAssertTrue(OptIn.cardOffers(welcome.preferences.store))
        await appear(WhatsNewCard(release: release,
                                  prefs: card.preferences, enrollment: card.enrollment))
        XCTAssertFalse(OptIn.cardOffers(card.preferences.store))
        XCTAssertTrue(OptIn.cardOffers(welcome.preferences.store))
        await appear(OptInWelcomePage(enrollment: welcome.enrollment))
        XCTAssertFalse(OptIn.cardOffers(welcome.preferences.store))
        XCTAssertTrue(OptIn.cardOffers(untouched.preferences.store))

        // Rendering the probe's forced states is never a real impression.
        await appear(WhatsNewCard(release: release, optInForced: true,
                                  prefs: untouched.preferences, enrollment: untouched.enrollment))
        await appear(OptInWelcomePage(forceOnline: true, enrollment: untouched.enrollment))
        XCTAssertTrue(OptIn.cardOffers(untouched.preferences.store))
    }

    private func appear<V: View>(_ view: V) async {
        let appeared = expectation(description: "The onboarding surface appeared")
        let host = NSHostingView(rootView: view.onAppear { appeared.fulfill() })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 680),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        await fulfillment(of: [appeared], timeout: 3)
    }

    func testTheBetaLineYieldsToRecentPlacesInANewTab() {
        let browser = libraryWindow()
        _ = browser.newTab()
        XCTAssertEqual(browser.active?.isBlank, true)
        XCTAssertTrue(browser.prefs.recentInNewTab)
        XCTAssertFalse(IPhoneAsk.newTabShows(in: browser))
        browser.prefs.recentInNewTab = false
        XCTAssertTrue(IPhoneAsk.newTabShows(in: browser))
        browser.prefs.recentInNewTab = true
        XCTAssertFalse(IPhoneAsk.newTabShows(in: browser))
    }

    func testRemovingOneSignupKeepsTheOtherSitesConnectivity() {
        let a = TestNews(), b = TestNews()
        var left: OptIn.Enrollment? = OptIn.Enrollment(store: store, site: a)
        let right = OptIn.Enrollment(store: isolatedWindows().preferences.store, site: b)
        a.paths.send(false)
        XCTAssertEqual(left?.online, false)
        XCTAssertTrue(right.online)
        weak var released: OptIn.Enrollment?
        released = left
        XCTAssertNotNil(released)
        left = nil
        XCTAssertNil(released)
        b.paths.send(false)
        XCTAssertFalse(right.online)
    }

    func testOnlySuccessfulSubmissionsChangeThePresentingApplication() async {
        let left = isolatedWindows()
        let right = isolatedWindows()
        let site = TestNews()
        let service = OptIn.Enrollment(store: left.preferences.store, site: site)
        let failed = await service.submit(email: "test@example.test", list: .iPhoneBeta, source: .welcome)
        XCTAssertEqual(Self.failure(failed), .unreachable)
        XCTAssertFalse(OptIn.askedBeta(left.preferences.store))
        site.response = .success(())
        _ = await service.submit(email: "test@example.test", list: .iPhoneBeta, source: .help)
        XCTAssertEqual(site.attempts, 2)
        XCTAssertTrue(OptIn.askedBeta(left.preferences.store))
        XCTAssertFalse(OptIn.askedBeta(right.preferences.store))
        XCTAssertFalse(OptIn.joined(left.preferences.store))
    }

    func testGivenHidesItOnLaterCards() {
        OptIn.remember(.news(iPhoneBeta: false), in: store)
        XCTAssertTrue(OptIn.joined(store))
        XCTAssertFalse(OptIn.askedBeta(store))
        XCTAssertFalse(OptIn.offered(store))
    }

    func testTickedBetaRemembersBoth() {
        OptIn.remember(.news(iPhoneBeta: true), in: store)
        XCTAssertTrue(OptIn.joined(store))
        XCTAssertTrue(OptIn.askedBeta(store))
    }

    func testBetaAloneLeavesTheCardOffering() {
        OptIn.remember(.iPhoneBeta, in: store)
        XCTAssertTrue(OptIn.askedBeta(store))
        XCTAssertFalse(OptIn.joined(store))
        XCTAssertTrue(OptIn.offered(store), "the iPhone beta from Settings isn't the updates list")
    }

    func testOnlyBooleansAreStored() {
        OptIn.remember(.news(iPhoneBeta: true), in: store)
        let kept = store.persistentDomain(forName: suite) ?? [:]
        XCTAssertEqual(Set(kept.keys), [OptIn.joinedKey, OptIn.betaKey])
        for value in kept.values { XCTAssertTrue(value is Bool || value is NSNumber, "\(value)") }
    }

    // MARK: - the request

    func testNewsBodyIsEmailSourceArchOnly() throws {
        let request = OptIn.request(email: "test+a@example.com", list: .news(iPhoneBeta: false), source: .whatsNew,
                                    base: URL(string: "https://searchbrowser.app/api/")!)
        XCTAssertEqual(request.url?.absoluteString, "https://searchbrowser.app/api/mac-list")
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["email", "source", "arch"])
        XCTAssertEqual(body["email"] as? String, "test+a@example.com")
        XCTAssertEqual(body["source"] as? String, "app-whats-new")
        XCTAssertTrue(["apple", "intel"].contains(body["arch"] as? String ?? ""))
    }

    func testTickedBetaAddsOnlyTheTick() throws {
        let request = OptIn.request(email: "test+b@example.com", list: .news(iPhoneBeta: true), source: .welcome)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["email", "source", "arch", "ios_beta"])
        XCTAssertEqual(body["ios_beta"] as? Bool, true)
        XCTAssertEqual(body["source"] as? String, "app-welcome")
    }

    func testBetaAloneGoesToIOSBetaWithEmailAndSource() throws {
        let request = OptIn.request(email: "test+c@example.com", list: .iPhoneBeta, source: .settings,
                                    base: URL(string: "https://searchbrowser.app/api/")!)
        XCTAssertEqual(request.url?.absoluteString, "https://searchbrowser.app/api/ios-beta")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["email", "source"])
        XCTAssertEqual(body["source"] as? String, "app-settings")
    }

    func testHeadersCarryNoVersionOrLanguage() {
        let request = OptIn.request(email: "test+d@example.com", list: .news(iPhoneBeta: false), source: .settings)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Search")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en")
        XCTAssertFalse(request.httpShouldHandleCookies)
        let config = OptIn.configuration()
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.urlCredentialStorage)
        config.timeoutIntervalForRequest = 1
        XCTAssertEqual(OptIn.configuration().timeoutIntervalForRequest, 15)
    }

    func testSourcesFitTheSitesRule() {
        for source in OptIn.Source.allCases {
            XCTAssertNotNil(source.rawValue.range(of: #"^[a-z0-9/#._-]{1,64}$"#, options: [.regularExpression, .caseInsensitive]))
        }
    }

    func testEmailIsCheckedBeforeSending() {
        XCTAssertEqual(OptIn.cleaned("  Test+E@Example.COM "), "test+e@example.com")
        XCTAssertNil(OptIn.cleaned("not an email"))
        XCTAssertNil(OptIn.cleaned("a@b"))
        XCTAssertNil(OptIn.cleaned(""))
    }

    // MARK: - sending, against a stand-in

    private func send(_ email: String, _ list: OptIn.List, status: Int) -> Result<Void, OptIn.Failure> {
        let token = UUID().uuidString
        let log = NotificationCenter.default.publisher(for: Notification.Name(token))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                if let item = notification.object as? Site.Seen { self?.seen.append(item) }
            }
        let config = OptIn.configuration()
        config.httpAdditionalHeaders = ["X-Test-Response": String(status), "X-Test-Observer": token]
        config.protocolClasses = [Site.self]
        let session = URLSession(configuration: config)
        let done = expectation(description: "answered")
        var outcome: Result<Void, OptIn.Failure>?
        defer { session.invalidateAndCancel() }
        let reply = OptIn.send(email: email, list: list, source: .whatsNew,
                               base: URL(string: "https://optin.test/api/")!, session: session).sink {
            outcome = $0
            done.fulfill()
        }
        withExtendedLifetime((log, reply)) { wait(for: [done], timeout: 5) }
        return outcome ?? .failure(.unreachable)
    }

    private static func failure(_ outcome: Result<Void, OptIn.Failure>) -> OptIn.Failure? {
        if case .failure(let f) = outcome { return f } else { return nil }
    }

    func testOneRequestPerPressWithTheBodyOnly() throws {
        let outcome = send("test+f@example.com", .news(iPhoneBeta: true), status: 200)
        XCTAssertNoThrow(try outcome.get())
        XCTAssertEqual(seen.count, 1, "one press, one request")
        let seen = try XCTUnwrap(self.seen.first)
        XCTAssertEqual(seen.url, "https://optin.test/api/mac-list")
        XCTAssertEqual(Set(seen.body.keys), ["email", "source", "arch", "ios_beta"])
        XCTAssertNil(seen.headers["Cookie"])
    }

    func testFailuresAreNotRetried() {
        XCTAssertEqual(Self.failure(send("test+g@example.com", .news(iPhoneBeta: false), status: 500)), .unreachable)
        XCTAssertEqual(seen.count, 1, "no retry")
        XCTAssertEqual(Self.failure(send("test+g@example.com", .news(iPhoneBeta: false), status: 400)), .notAnEmail)
        XCTAssertEqual(Self.failure(send("test+g@example.com", .news(iPhoneBeta: false), status: 429)), .tooMany)
        XCTAssertEqual(seen.count, 3)
    }

    func testABadAddressSendsNothing() {
        XCTAssertEqual(Self.failure(send("nope", .news(iPhoneBeta: false), status: 200)), .notAnEmail)
        XCTAssertTrue(seen.isEmpty)
    }

    func testFailureLeavesNothingRemembered() {
        _ = send("test+h@example.com", .news(iPhoneBeta: true), status: 503)
        XCTAssertTrue(OptIn.offered(store))
    }
}

/// The site, as far as these tests go: it notes what came and answers with
/// the status it is given.
private final class Site: URLProtocol {
    struct Seen { let url: String; let body: [String: Any]; let headers: [String: String] }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let token = request.value(forHTTPHeaderField: "X-Test-Observer") ?? ""
        let status = Int(request.value(forHTTPHeaderField: "X-Test-Response") ?? "") ?? 500
        let item = Seen(url: request.url?.absoluteString ?? "", body: body, headers: request.allHTTPHeaderFields ?? [:])
        NotificationCenter.default.post(name: Notification.Name(token), object: item)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"ok":true}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
