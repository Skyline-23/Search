import Combine
import LocalAuthentication
import AppKit
import WebKit
import XCTest
@testable import Search

@MainActor
final class SignInServicesTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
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
        let changes = PassthroughSubject<WKWebView, Never>()
        var offerChanges: AnyPublisher<WKWebView, Never> { changes.eraseToAnyPublisher() }
        let permission = PasskeyPermission(source: nil)
        let securityKeysPossible = false
        let activity = PasskeyActivity()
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
        let windows = isolatedWindows { app in
            app.signIn.passwords = accounts
            app.signIn.passkeys = keys
        }
        return windows.makeWindow(record: WindowRecord())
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

    func testApprovalIsScopedToTheApplicationSiteAndBrowsingMode() throws {
        let first = isolatedWindows()
        let second = isolatedWindows()
        let protection = first.passwordProtection
        let probe = try XCTUnwrap(protection.probe)
        probe.answer = true
        var results: [Bool] = []
        var subscriptions = Set<AnyCancellable>()
        func read(_ value: AnyPublisher<Bool, Never>) {
            value.sink { results.append($0) }.store(in: &subscriptions)
        }
        read(protection.ask("login.example.com", shy: false))
        probe.answer = false
        read(protection.ask("accounts.example.com", shy: false))
        read(protection.prove("show"))
        read(protection.ask("login.example.com", shy: true))
        read(protection.ask("different.example.org", shy: false))
        read(second.passwordProtection.ask("login.example.com", shy: false))
        XCTAssertEqual(results, [true, true, false, false, false, false])
        XCTAssertTrue(protection.fresh("example.com"))
        XCTAssertFalse(second.passwordProtection.fresh())
        protection.age(60)
        XCTAssertFalse(protection.fresh("example.com"))
        protection.never.insert("example.com")
        XCTAssertTrue(protection.isNever("accounts.example.com"))
        XCTAssertFalse(second.passwordProtection.isNever("accounts.example.com"))
    }

    func testLockWhileAskingRefusesTheFillAndDropsLateReplies() {
        final class Delayed: DeviceOwner {
            let canAuthenticate = true
            let response = PassthroughSubject<OwnerProof, Never>()
            var cancellations = 0
            func evaluate(_ reason: String) -> AnyPublisher<OwnerProof, Never> {
                response.handleEvents(receiveCancel: { [weak self] in self?.cancellations += 1 }).eraseToAnyPublisher()
            }
        }
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        let owner = Delayed()
        let protection = PasswordProtection(settings: isolatedWindows().preferences.store, owner: owner,
            locks: ScreenLock.events(workspace: workspace, distributed: distributed))
        var results: [Bool] = []
        let request = protection.ask("example.com", shy: false)
        let pending = request.sink { results.append($0) }
        XCTAssertTrue(protection.asking)
        let overlapping = request.sink { results.append($0) }
        XCTAssertEqual(results, [false])
        distributed.post(name: .init("com.apple.screenIsLocked"), object: nil)
        XCTAssertEqual(results, [false, false])
        XCTAssertEqual(owner.cancellations, 1)
        XCTAssertFalse(protection.asking)
        owner.response.send(.approved(LAContext()))
        XCTAssertFalse(protection.fresh())
        let next = request.sink { results.append($0) }
        owner.response.send(.approved(LAContext()))
        XCTAssertTrue(protection.fresh())
        owner.response.send(.refused)
        XCTAssertTrue(protection.fresh())
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertFalse(protection.fresh())
        XCTAssertEqual(results, [false, false, true])
        let cancelled = request.sink { _ in XCTFail("Cancelled question received an answer") }
        cancelled.cancel()
        XCTAssertFalse(protection.asking)
        let empty = request.sink { results.append($0) }
        owner.response.send(completion: .finished)
        XCTAssertEqual(results, [false, false, true, false])
        XCTAssertFalse(protection.asking)
        withExtendedLifetime((pending, overlapping, next, empty)) {}
    }

    func testOnlyAPasswordWithoutAPasscodeCanSkipTheSystemQuestion() {
        func error(_ code: LAError.Code, domain: String = LAErrorDomain) -> NSError {
            NSError(domain: domain, code: code.rawValue)
        }
        XCTAssertTrue(OwnerProof.unavailable(error(.passcodeNotSet)).allowsPassword)
        XCTAssertFalse(OwnerProof.unavailable(error(.passcodeNotSet, domain: "test")).allowsPassword)
        XCTAssertFalse(OwnerProof.unavailable(error(.invalidContext)).allowsPassword)
        XCTAssertFalse(OwnerProof.unavailable(nil).allowsPassword)
    }

    func testTwoWindowsCanAnswerInReverseOrderWithoutSharingAccounts() throws {
        let a = Accounts(), b = Accounts()
        let first = window(a, "ann", keys: Keys())
        let second = window(b, "bob", keys: Keys())
        defer { first.closeAll(); second.closeAll() }
        first.prefs.fillsPasswords = true
        first.prefs.asksBeforeFilling = true
        XCTAssertFalse(second.prefs.asksBeforeFilling)
        second.prefs.fillsPasswords = true
        second.prefs.asksBeforeFilling = true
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
        defer { browser.closeAll() }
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
        defer { browser.closeAll() }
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
        defer { browser.closeAll() }
        prefs.fillsPasswords = true
        prefs.asksBeforeFilling = true
        _ = try show(browser)
        browser.choose(try XCTUnwrap(browser.suggesting?.logins.first))
        let pending = try XCTUnwrap(accounts.answer)
        pending.send(true)
        pending.send(true)
        XCTAssertEqual(accounts.reads, ["ann"])
    }

    func testOnlyThisCoordinatorCanRefreshTheFocusedFieldsPasskeys() throws {
        let a = Keys(), b = Keys()
        let first = window(Accounts(), "ann", keys: a)
        let second = window(Accounts(), "bob", keys: b)
        defer { first.closeAll(); second.closeAll() }
        let page = try show(first, buildWebView: true)
        let other = try show(second, buildWebView: true)
        let id = Data([3, 4])
        a.offers = [.init(id: id, name: "ann", provider: "Test")]
        b.changes.send(page.web)
        a.changes.send(other.web)
        XCTAssertEqual(first.suggesting?.passkeys.count, 0)
        a.changes.send(page.web)
        XCTAssertEqual(first.suggesting?.passkeys.map(\.id), [id])
        XCTAssertEqual(second.suggesting?.passkeys.count, 0)
        XCTAssertTrue(a.signed.isEmpty)
        XCTAssertTrue(b.signed.isEmpty)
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
