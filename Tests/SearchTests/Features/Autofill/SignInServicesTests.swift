import Combine
import AppKit
import WebKit
import XCTest
@testable import Search

extension Browser {
    convenience init(record: WindowRecord?, signIn: SignInServices) {
        var app = AppDependencies.live
        app.launch = .init()
        app.signIn = { signIn }
        self.init(record: record, dependencies: app.window(for: record, in: Browsers.isolated(application: app)))
    }

    convenience init(testAppleLink link: AppleLink) {
        let apple = ApplePasswords(makeLink: { link })
        self.init(record: WindowRecord(), signIn: SignInServices(
            passwords: SignInServicesTests.Accounts(),
            library: KeychainPasswords(), apple: apple, passkeys: Passkeys()
        ))
    }
}

@MainActor
final class SignInServicesTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() {
        _ = NSApplication.shared
    }

    fileprivate final class Accounts: PasswordAccess {
        var user: String?
        var answer: PassthroughSubject<Bool, Never>?
        var reads: [String] = []
        var cancellations = 0

        func accounts(_ host: String, _ wide: Bool) -> [Kept] {
            user.map { [Kept(host: host, user: $0)] } ?? []
        }

        func ask(_ host: String, _ shy: Bool) -> AnyPublisher<Bool, Never> {
            let question = PassthroughSubject<Bool, Never>()
            answer = question
            return question.handleEvents(receiveCancel: { [weak self] in
                self?.cancellations += 1
            }).eraseToAnyPublisher()
        }

        func login(_ kept: Kept) -> Login? {
            reads.append(kept.user)
            return nil
        }

        func touch(_ kept: Kept) { XCTFail("An unreadable account must not be marked used") }
    }

    private final class Keys: PasskeyHandling {
        var offers: [Passkeys.Offered] = []
        var signed: [Data] = []
        var requests = [ObjectIdentifier]()
        var cancelled = [String]()
        var forgotten = [ObjectIdentifier]()

        func perform(_ body: [String: Any], from caller: Passkeys.Caller) -> AnyPublisher<[String: Any], Never> {
            if let web = caller.web { requests.append(ObjectIdentifier(web)) }
            return Just(["handled": true]).eraseToAnyPublisher()
        }

        func cancel(token: String?) { if let token { cancelled.append(token) } }
        func forget(_ web: WKWebView) { forgotten.append(ObjectIdentifier(web)) }

        func offered(in web: WKWebView?) -> [Passkeys.Offered] { offers }
        func sign(in web: WKWebView, with id: Data) { signed.append(id) }
    }

    private func window(_ accounts: Accounts, _ user: String, keys: Keys) -> Browser {
        accounts.user = user
        return Browser(record: WindowRecord(), signIn: SignInServices(
            passwords: accounts,
            library: KeychainPasswords(), apple: ApplePasswords(makeLink: { StandInLink() }), passkeys: keys
        ))
    }

    private func show(_ browser: Browser, buildWebView: Bool = false) throws -> Tab {
        browser.newTab()
        let tab = try XCTUnwrap(browser.tabs.last)
        if buildWebView { _ = tab.web }
        tab.restore(url: try XCTUnwrap(URL(string: "https://login.example.test/")), title: "Sign in")
        browser.activeID = tab.id
        tab.report(.field(CGRect(x: 40, y: 120, width: 280, height: 30), passwords: true, name: false, wide: true, code: false, fill: nil))
        var list = try XCTUnwrap(browser.suggesting)
        list.shown = Date().addingTimeInterval(-1)
        browser.testSuggest(list)
        return tab
    }

    func testTwoWindowsCanAnswerInReverseOrderWithoutSharingAccounts() throws {
        let a = Accounts(), b = Accounts()
        let first = window(a, "ann", keys: Keys())
        let second = window(b, "bob", keys: Keys())
        let prefs = first.prefs
        let saved = (prefs.fillsPasswords, prefs.asksBeforeFilling)
        defer {
            (prefs.fillsPasswords, prefs.asksBeforeFilling) = saved
            first.closeAll()
            second.closeAll()
        }
        prefs.fillsPasswords = true
        prefs.asksBeforeFilling = true
        _ = try show(first)
        _ = try show(second)
        XCTAssertEqual(first.suggesting?.logins.map(\.user), ["ann"])
        XCTAssertEqual(second.suggesting?.logins.map(\.user), ["bob"])
        first.choose(try XCTUnwrap(first.suggesting?.logins.first))
        second.choose(try XCTUnwrap(second.suggesting?.logins.first))
        XCTAssertTrue(a.reads.isEmpty && b.reads.isEmpty)
        try XCTUnwrap(b.answer).send(true)
        try XCTUnwrap(a.answer).send(false)
        XCTAssertEqual(b.reads, ["bob"])
        XCTAssertTrue(a.reads.isEmpty)
    }

    func testNavigationDuringAuthenticationPreventsSecretRead() throws {
        let accounts = Accounts()
        let browser = window(accounts, "ann", keys: Keys())
        let prefs = browser.prefs
        let saved = (prefs.fillsPasswords, prefs.asksBeforeFilling)
        defer {
            (prefs.fillsPasswords, prefs.asksBeforeFilling) = saved
            browser.closeAll()
        }
        prefs.fillsPasswords = true
        prefs.asksBeforeFilling = true
        let tab = try show(browser)
        browser.choose(try XCTUnwrap(browser.suggesting?.logins.first))
        tab.restore(url: try XCTUnwrap(URL(string: "https://other.example.test/")), title: "Other")
        try XCTUnwrap(accounts.answer).send(true)
        XCTAssertTrue(accounts.reads.isEmpty)
    }

    func testClosingAWindowDuringProofReleasesThePromptAndNeverReadsThePassword() throws {
        let accounts = Accounts()
        let browser = window(accounts, "ann", keys: Keys())
        let prefs = browser.prefs
        let saved = (prefs.fillsPasswords, prefs.asksBeforeFilling)
        defer {
            (prefs.fillsPasswords, prefs.asksBeforeFilling) = saved
            browser.closeAll()
        }
        prefs.fillsPasswords = true
        prefs.asksBeforeFilling = true
        _ = try show(browser)
        browser.choose(try XCTUnwrap(browser.suggesting?.logins.first))
        let pending = try XCTUnwrap(accounts.answer)
        XCTAssertEqual(accounts.cancellations, 0)
        browser.closeAll()
        XCTAssertEqual(accounts.cancellations, 1)
        pending.send(true)
        XCTAssertTrue(accounts.reads.isEmpty)
    }

    func testASecondDeliveryCannotReadTheAccountTwice() throws {
        let accounts = Accounts()
        let browser = window(accounts, "ann", keys: Keys())
        let prefs = browser.prefs
        let saved = (prefs.fillsPasswords, prefs.asksBeforeFilling)
        defer {
            (prefs.fillsPasswords, prefs.asksBeforeFilling) = saved
            browser.closeAll()
        }
        prefs.fillsPasswords = true
        prefs.asksBeforeFilling = true
        _ = try show(browser)
        browser.choose(try XCTUnwrap(browser.suggesting?.logins.first))
        let pending = try XCTUnwrap(accounts.answer)
        pending.send(true)
        pending.send(true)
        XCTAssertEqual(accounts.reads, ["ann"])
    }

    func testPasskeyChoiceUsesTheCoordinatorThatOfferedIt() throws {
        let keys = Keys(), accounts = Accounts()
        let id = Data([1, 2])
        keys.offers = [.init(id: id, name: "ann", provider: "Test")]
        let browser = window(accounts, "ann", keys: keys)
        defer { browser.closeAll() }
        _ = try show(browser, buildWebView: true)
        browser.choose(try XCTUnwrap(browser.suggesting?.passkeys.first))
        XCTAssertEqual(keys.signed, [id])
        XCTAssertNil(accounts.answer)
        XCTAssertTrue(accounts.reads.isEmpty)
    }

    func testPasskeyRepliesBelongToOneRequestAndResolveOnlyOnce() {
        let before = Passkeys.Reply()
        let after = Passkeys.Reply()
        var replies = [String]()
        before.resolve(["id": "immediate"])
        let a = before.result.sink { replies.append($0["id"] as? String ?? "") }
        let b = after.result.sink { replies.append($0["id"] as? String ?? "") }
        defer { a.cancel(); b.cancel() }
        XCTAssertEqual(replies, ["immediate"])
        before.resolve(["id": "repeated"])
        after.resolve(["id": "asynchronous"])
        after.resolve(["id": "repeated"])
        XCTAssertEqual(replies, ["immediate", "asynchronous"])
    }

    func testPageRequestsCancellationAndTeardownUseTheWindowCoordinator() async throws {
        let first = Keys(), next = Keys()
        let a = window(Accounts(), "ann", keys: first)
        let b = window(Accounts(), "bob", keys: next)
        defer { a.closeAll(); b.closeAll() }
        a.newTab()
        let tab = try XCTUnwrap(a.tabs.last)
        let web = tab.web
        let id = ObjectIdentifier(web)
        func message(_ kind: String) async throws {
            _ = try await web.callAsyncJavaScript(
                "return await window.webkit.messageHandlers.officePasskeys.postMessage({kind, token: 'probe'});",
                arguments: ["kind": kind], in: nil, contentWorld: Web.world)
        }
        try await message("request")
        try await message("cancel")
        XCTAssertEqual(first.requests, [id])
        XCTAssertEqual(first.cancelled, ["probe"])
        XCTAssertTrue(next.requests.isEmpty)

        first.forgotten.removeAll()
        a.prepare(tab)
        XCTAssertTrue(first.forgotten.isEmpty)
        tab.didCommit()
        XCTAssertEqual(first.forgotten, [id])

        b.prepare(tab)
        XCTAssertEqual(first.forgotten, [id, id])
        try await message("request")
        XCTAssertEqual(next.requests, [id])
        tab.close()
        XCTAssertEqual(next.forgotten, [id])
    }
}
