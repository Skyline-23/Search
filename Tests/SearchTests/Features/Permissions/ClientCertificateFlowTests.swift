import AppKit
import Combine
@testable import SitePermissions
import WebKit
import XCTest
@testable import Search

/// No user keychain or system picker. Hold either half of the request to
/// verify that only the page which asked can receive or remember an answer.
@MainActor
final class ClientCertificateFlowTests: XCTestCase {
    private actor Probe: ClientCertificateQuery, ClientCertificateSource {
        enum Pause { case none, list, credential }

        let pause: Pause
        private var waiter: CheckedContinuation<Void, Never>?
        private(set) var searches = 0
        private(set) var choices = [Data]()
        private var available = [Data([1])]

        init(pause: Pause = .none) { self.pause = pause }

        nonisolated func query() -> any ClientCertificateQuery { self }

        func find(in space: URLProtectionSpace) async -> ClientCertificateOffer {
            searches += 1
            if pause == .list { await suspend() }
            return .choices(available.map {
                ClientIdentity(certificate: $0, name: "Example", issuer: "Fixture", expires: nil)
            })
        }

        func credential(for certificate: Data) async -> URLCredential? {
            choices.append(certificate)
            if pause == .credential { await suspend() }
            return URLCredential(user: "fixture", password: "", persistence: .none)
        }

        func replaceLeaf() { available = [Data([2])] }
        var waiting: Bool { waiter != nil }
        private func suspend() async { await withCheckedContinuation { waiter = $0 } }
        func resume() { waiter?.resume(); waiter = nil }
    }

    @MainActor
    private final class Answers {
        var users = [String?]()
        var dispositions = [URLSession.AuthChallengeDisposition]()

        func reply() -> AuthenticationReply {
            AuthenticationReply(dismissed: (.useCredential, nil)) { replies in
                replies.sink { [self] disposition, credential in
                    dispositions.append(disposition)
                    users.append(credential?.user)
                }
            }
        }
    }

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func makeBrowser(_ probe: Probe) -> Browser {
        _ = NSApplication.shared
        let windows = isolatedWindows {
            $0.permissions.certificates = ClientCertificates(source: probe)
            $0.permissions.certificates.answerInTest = 0
        }
        let browser = windows.makeWindow(record: WindowRecord())
        windows.register(browser)
        return browser
    }

    private func makeTab(in browser: Browser, shy: Bool = false, store: WKWebsiteDataStore? = nil) -> Tab {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store ?? .nonPersistent()
        let tab = Tab(services: browser.pageServices, shy: shy, configuration: config)
        browser.insert(tab, at: browser.tabs.count)
        browser.prepare(tab)
        browser.activeID = tab.id
        return tab
    }

    private func request(_ browser: Browser, _ tab: Tab, _ answers: Answers) {
        let space = URLProtectionSpace(host: "example.test", port: 443, protocol: "https", realm: nil,
                                       authenticationMethod: NSURLAuthenticationMethodClientCertificate)
        browser.clientCertificate(tab.web, space, answers.reply())
    }

    private func wait(_ label: String, until ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await ready()) {
            guard ContinuousClock.now < deadline else { return XCTFail(label) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testOnePickerPerSiteAndOnlyAnExactAvailableLeafIsReused() async throws {
        let probe = Probe()
        let browser = makeBrowser(probe)
        let page = makeTab(in: browser)
        let replies = Answers()
        let store = browser.webPermissions.certificates
        request(browser, page, replies)
        request(browser, page, replies)
        try await wait("joined replies") { replies.users.count == 2 }
        let count = await probe.searches
        XCTAssertEqual(count, 1)
        XCTAssertEqual(store.askedInTest.count, 1)
        XCTAssertEqual(replies.users, ["fixture", "fixture"])
        store.answerInTest = nil
        request(browser, page, replies)
        try await wait("previous choice") { replies.users.count == 3 }
        XCTAssertEqual(store.askedInTest.count, 1)
        await probe.replaceLeaf()
        request(browser, page, replies)
        try await wait("new leaf") { replies.users.count == 4 }
        XCTAssertEqual(store.askedInTest.count, 2)
        XCTAssertEqual(replies.users, ["fixture", "fixture", "fixture", nil])
        XCTAssertEqual(replies.dispositions, Array(repeating: .useCredential, count: 4))
    }

    func testPrivateTabsStoresAndApplicationsHaveSeparateChoices() async throws {
        let probe = Probe()
        let browser = makeBrowser(probe)
        let replies = Answers()
        let store = browser.webPermissions.certificates
        let a = makeTab(in: browser, store: WKWebsiteDataStore(forIdentifier: UUID()))
        request(browser, a, replies)
        try await wait("regular choice") { replies.users.count == 1 }
        let b = makeTab(in: browser, store: WKWebsiteDataStore(forIdentifier: UUID()))
        request(browser, b, replies)
        try await wait("other space") { replies.users.count == 2 }
        let c = makeTab(in: browser, shy: true)
        request(browser, c, replies)
        try await wait("private choice") { replies.users.count == 3 }
        request(browser, c, replies)
        try await wait("same private page") { replies.users.count == 4 }
        XCTAssertEqual(store.askedInTest.count, 3)
        XCTAssertEqual(store.chosen.count, 2)
        XCTAssertNotNil(store.chosenInPrivate[c.id])
        browser.close(c)
        XCTAssertNil(store.chosenInPrivate[c.id])
        XCTAssertEqual(store.chosen.count, 2)
        XCTAssertTrue(makeBrowser(probe).webPermissions.certificates.chosen.isEmpty)
    }

    func testLeavingBeforeLookupOrCredentialCompletionNeverRemembersAChoice() async throws {
        for pause in [Probe.Pause.list, .credential] {
            let probe = Probe(pause: pause)
            let browser = makeBrowser(probe)
            let tab = makeTab(in: browser)
            let replies = Answers()
            request(browser, tab, replies)
            try await wait("suspended lookup") { await probe.waiting }
            tab.didCommit()
            await probe.resume()
            try await wait("abandoned reply") { !replies.users.isEmpty }
            XCTAssertEqual(replies.users, [nil])
            XCTAssertTrue(browser.webPermissions.certificates.chosen.isEmpty)
            XCTAssertTrue(browser.prompts.certificateAsks.isEmpty)
        }
    }

    func testClosingDuringLookupResolvesAllWaitersWithoutWaitingForTheWorker() async throws {
        let probe = Probe(pause: .list)
        let browser = makeBrowser(probe)
        let tab = makeTab(in: browser)
        let answers = Answers()
        request(browser, tab, answers)
        request(browser, tab, answers)
        try await wait("worker started") { await probe.waiting }
        browser.close(tab)
        XCTAssertEqual(answers.users, [nil, nil])
        await probe.resume()
        await Task.yield()
        XCTAssertEqual(answers.users, [nil, nil])
        XCTAssertTrue(browser.webPermissions.certificates.askedInTest.isEmpty)
    }

    func testAgentTabsAreRefusedBeforeAndAfterLookup() async throws {
        let probe = Probe(pause: .list)
        let browser = makeBrowser(probe)
        let page = makeTab(in: browser)
        let answers = Answers()
        page.agent = true
        request(browser, page, answers)
        XCTAssertEqual(answers.users, [nil])
        let initial = await probe.searches
        XCTAssertEqual(initial, 0)
        page.agent = false
        request(browser, page, answers)
        try await wait("worker started") { await probe.waiting }
        page.agent = true
        await probe.resume()
        try await wait("ownership rechecked") { answers.users.count == 2 }
        XCTAssertEqual(answers.users, [nil, nil])
        XCTAssertTrue(browser.webPermissions.certificates.askedInTest.isEmpty)
    }
}
