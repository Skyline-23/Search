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
            passwords: .init(accounts: { _, _ in [] }, ask: { _, _, answer in answer(false) },
                             login: { _ in nil }, touch: { _ in }),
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

    private final class Accounts {
        var answer: ((Bool) -> Void)?
        var reads: [String] = []

        func passwords(for user: String) -> SignInServices.Passwords {
            .init(accounts: { host, _ in [Kept(host: host, user: user)] },
                  ask: { _, _, answer in self.answer = answer },
                  login: { self.reads.append($0.user); return nil },
                  touch: { _ in XCTFail("An unreadable account must not be marked used") })
        }
    }

    private final class Keys: PasskeyHandling {
        var offers: [Passkeys.Offered] = []
        var signed: [Data] = []
        var requests = [ObjectIdentifier]()
        var cancelled = [String]()
        var forgotten = [ObjectIdentifier]()

        func perform(_ body: [String: Any], from caller: Passkeys.Caller, delegated: Bool,
                     answer: @escaping ([String: Any]) -> Void) {
            XCTAssertFalse(delegated)
            if let web = caller.web { requests.append(ObjectIdentifier(web)) }
            answer(["handled": true])
        }

        func cancel(token: String?) { if let token { cancelled.append(token) } }
        func forget(_ web: WKWebView) { forgotten.append(ObjectIdentifier(web)) }

        func offered(in web: WKWebView?) -> [Passkeys.Offered] { offers }
        func sign(in web: WKWebView, with id: Data) { signed.append(id) }
    }

    private func window(_ accounts: Accounts, _ user: String, keys: Keys) -> Browser {
        Browser(record: WindowRecord(), signIn: SignInServices(
            passwords: accounts.passwords(for: user),
            library: KeychainPasswords(), apple: ApplePasswords(makeLink: { StandInLink() }), passkeys: keys
        ))
    }

    private func show(_ browser: Browser, buildWebView: Bool = false) throws -> Tab {
        browser.newTab()
        let tab = try XCTUnwrap(browser.tabs.last)
        if buildWebView { _ = tab.web }
        tab.restore(url: try XCTUnwrap(URL(string: "https://login.example.test/")), title: "Sign in")
        browser.activeID = tab.id
        tab.onField?(tab, CGRect(x: 40, y: 120, width: 280, height: 30), true, false, true, false, nil)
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
        try XCTUnwrap(b.answer)(true)
        try XCTUnwrap(a.answer)(false)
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
        try XCTUnwrap(accounts.answer)(true)
        XCTAssertTrue(accounts.reads.isEmpty)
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
