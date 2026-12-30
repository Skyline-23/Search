import Network
import WebKit
import XCTest
@testable import ExtensionRelay
@testable import Search

/// The proxy's own rules, without a proxy running: what a typed setting is
/// allowed to be, which addresses stay direct, what the stores and Search's
/// own sessions are given, and where the password lives.
///
/// Built on the checks in #510 (@standby2025), with the review's cases added:
/// a port smuggled into the host field, an IPv6 address in brackets, and the
/// password gone when the proxy is turned off. That local addresses stay
/// direct is not here: the excluded domains never read back, so it is proven
/// against a running proxy instead (Tests/proxy_live.py).
@MainActor
final class ProxyTests: XCTestCase {
    @MainActor private final class Controller: ProxyController {
        var said: [String] = []
        weak var switching: BrowserProxy.Authority?
        func announceProxy(_ message: String) { said.append(message) }
        func credentials(for challenge: ProxyChallenge, controller: String) async -> ProxyCredentials? {
            switching?.assign("other", owner: self)
            switching?.assign(controller, owner: self)
            return ProxyCredentials(username: controller, password: "fixture")
        }
    }

    func testAReplacementControllerCannotInheritAnOutstandingAnswer() async {
        let owner = Controller()
        let authority = BrowserProxy.Authority("original", owner: owner)
        let request = ProxyChallenge(url: "https://site.example", method: "GET", proxyHost: "proxy.example",
                                     proxyPort: 80, realm: "Example", scheme: "basic")
        owner.switching = authority
        let stale = await authority.credentials(for: request)
        XCTAssertNil(stale)
        owner.switching = nil
        let fresh = await authority.credentials(for: request)
        XCTAssertEqual(fresh?.username, "original")
        authority.assign("", owner: nil)
        let forgotten = await authority.credentials(for: request)
        XCTAssertNil(forgotten)
    }

    private final class Passwords: ProxyPasswordStore {
        var kept: [String] = []
        var forgotten = 0
        var refusesWrites = false

        func read() -> String { kept.last ?? "" }
        func write(_ password: String) throws {
            if refusesWrites { throw CocoaError(.fileWriteUnknown) }
            kept.append(password)
        }
        func forget() { forgotten += 1 }
    }

    private func makeProxy(_ defaults: UserDefaults, passwords: Passwords? = nil,
                           separate: Bool = false) -> BrowserProxy {
        BrowserProxy(defaults: defaults, passwords: passwords ?? Passwords(), sessions: ProxySessions(), separateProfiles: separate)
    }

    override func setUp() {
        super.setUp()
        // The keychain here must be the in-memory one: a test binary has no
        // entitlement for the real item and would be refused (-34018).
        TestWorld.enter()
    }

    private func settings(_ name: String = #function) throws -> (UserDefaults, String) {
        let suite = "SearchProxyTests.\(name).\(UUID())"
        return (try XCTUnwrap(UserDefaults(suiteName: suite)), suite)
    }

    func testAPortInTheHostFieldIsRefusedRatherThanLoadingNothing() {
        // It passed every check before, then resolved to nothing at all, so
        // the browser looked broken with a proxy that was never reached.
        var value = ProxySettingsValue(mode: .http, host: "localhost:8080", port: "7890")
        XCTAssertNotNil(value.validation)
        XCTAssertNil(value.bare)
        XCTAssertNil(value.configuration(password: ""))

        value.host = "localhost"
        XCTAssertNil(value.validation)
        XCTAssertEqual(value.bare, "localhost")
    }

    func testAnIPv6AddressIsTakenInBracketsOrWithout() {
        for host in ["::1", "[::1]", "fe80::1", "[fe80::1]"] {
            let value = ProxySettingsValue(mode: .socks5, host: host, port: "1080")
            XCTAssertNil(value.validation, host)
            XCTAssertEqual(value.bare, host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), host)
            XCTAssertNotNil(value.configuration(password: ""), host)
        }
        // A colon is only ever an address's, never a port's.
        for host in ["example.com:3128", "[::1]:1080", "::1:bad:"] {
            XCTAssertNotNil(ProxySettingsValue(mode: .socks5, host: host, port: "1080").validation, host)
        }
    }

    func testAHalfFilledSettingProxiesNothing() {
        for (host, port) in [("", "7890"), ("127.0.0.1", ""), ("127.0.0.1", "0"),
                             ("127.0.0.1", "65536"), ("127.0.0.1", "abc"),
                             ("https://127.0.0.1", "7890"), ("127.0.0.1/path", "7890"),
                             ("user@127.0.0.1", "7890"), ("127.0.0.1 2", "7890")] {
            let value = ProxySettingsValue(mode: .http, host: host, port: port)
            XCTAssertNotNil(value.validation, "\(host):\(port)")
            XCTAssertNil(value.configuration(password: ""), "\(host):\(port)")
        }
        // Off is not half-filled, it is off.
        let off = ProxySettingsValue(mode: .system, host: "127.0.0.1", port: "7890")
        XCTAssertNil(off.validation)
        XCTAssertNil(off.configuration(password: ""))
    }

    func testAProxyThatCannotBeReachedFailsRatherThanGoingDirect() throws {
        for mode in [ProxySettingsValue.Mode.http, .socks5] {
            let value = ProxySettingsValue(mode: mode, host: "127.0.0.1", port: "7890")
            let proxy = try XCTUnwrap(value.configuration(password: ""))
            XCTAssertFalse(proxy.allowFailover, "\(mode)")
        }
    }

    func testEveryStoreItWasPutOnFollowsASavedChange() throws {
        let (defaults, suite) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let proxy = makeProxy(defaults)

        let space = WKWebsiteDataStore(forIdentifier: UUID())
        let shy = WKWebsiteDataStore.nonPersistent()
        proxy.attach(space, profile: Profile.personalID)
        proxy.attach(shy, profile: Profile.personalID, private: true)
        XCTAssertTrue(space.proxyConfigurations.isEmpty)

        try proxy.save(ProxySettingsValue(mode: .socks5, host: "127.0.0.1", port: "1080"), password: "")
        // A private tab's store is left out of WebsiteStores.all on purpose,
        // so it has to be followed here or a private tab would go direct.
        XCTAssertEqual(space.proxyConfigurations.count, 1)
        XCTAssertEqual(shy.proxyConfigurations.count, 1)

        try proxy.save(ProxySettingsValue(mode: .system), password: "")
        XCTAssertTrue(space.proxyConfigurations.isEmpty)
        XCTAssertTrue(shy.proxyConfigurations.isEmpty)
    }

    func testAStoreMadeAfterwardsIsGivenTheProxyToo() throws {
        let (defaults, suite) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let proxy = makeProxy(defaults)
        try proxy.save(ProxySettingsValue(mode: .http, host: "127.0.0.1", port: "7890"), password: "")

        let later = WKWebsiteDataStore(forIdentifier: UUID())
        proxy.attach(later, profile: Profile.personalID)
        XCTAssertEqual(later.proxyConfigurations.count, 1)
    }

    func testASavedSettingComesBackButAnInvalidOneIsRefused() throws {
        let (defaults, suite) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let proxy = makeProxy(defaults)

        XCTAssertThrowsError(try proxy.save(ProxySettingsValue(mode: .http, host: "", port: ""), password: ""))
        XCTAssertEqual(proxy.value.mode, .system)

        try proxy.save(ProxySettingsValue(mode: .socks5, host: "10.0.0.2", port: "1080", username: "me"), password: "")
        let again = makeProxy(defaults)
        XCTAssertEqual(again.value, ProxySettingsValue(mode: .socks5, host: "10.0.0.2", port: "1080", username: "me"))
    }

    func testThePasswordIsKeptOnlyWhileAProxyNamesAUser() throws {
        let (defaults, suite) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let passwords = Passwords()
        let proxy = makeProxy(defaults, passwords: passwords)

        // No user, so nothing to keep even when a password is typed.
        try proxy.save(ProxySettingsValue(mode: .http, host: "127.0.0.1", port: "7890"), password: "secret")
        XCTAssertEqual(passwords.kept, [""])
        XCTAssertEqual(proxy.savedPassword, "")

        try proxy.save(ProxySettingsValue(mode: .http, host: "127.0.0.1", port: "7890", username: "me"),
                       password: "secret")
        XCTAssertEqual(passwords.kept.last, "secret")
        XCTAssertEqual(proxy.savedPassword, "secret")

        // Turned off: gone, and not merely overwritten with an empty one.
        try proxy.save(ProxySettingsValue(mode: .system), password: "secret")
        XCTAssertEqual(passwords.forgotten, 1)
        XCTAssertEqual(proxy.savedPassword, "")
    }

    func testAKeychainThatRefusesLeavesTheProxyAsItWas() throws {
        let (defaults, suite) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let passwords = Passwords()
        passwords.refusesWrites = true
        let proxy = makeProxy(defaults, passwords: passwords)
        let store = WKWebsiteDataStore(forIdentifier: UUID())
        proxy.attach(store, profile: Profile.personalID)

        XCTAssertThrowsError(try proxy.save(
            ProxySettingsValue(mode: .http, host: "127.0.0.1", port: "7890", username: "me"), password: "secret"))
        XCTAssertEqual(proxy.value.mode, .system)
        XCTAssertTrue(store.proxyConfigurations.isEmpty)
        XCTAssertNil(defaults.data(forKey: "network.proxy"))
    }

    func testATestRunKeepsThePasswordInMemoryAndLeavesTheKeychainAlone() throws {
        XCTAssertTrue(Store.testing, "these tests run with SEARCH_PROBE set")
        let secret = ProxySecret()
        secret.forget()
        XCTAssertEqual(secret.read(), "")
        try secret.write("secret")
        XCTAssertEqual(secret.read(), "secret")
        secret.forget()
        XCTAssertEqual(secret.read(), "")
    }

    func testTheSameProxySettingsInTwoAppsKeepSeparateCredentialsAndSessions() throws {
        let (a, domainA) = try settings()
        let (b, domainB) = try settings()
        defer {
            a.removePersistentDomain(forName: domainA)
            b.removePersistentDomain(forName: domainB)
        }
        let first = makeProxy(a)
        let second = makeProxy(b)
        let initial = second.sessions.session
        let value = ProxySettingsValue(mode: .http, host: "127.0.0.1", port: "7890", username: "local")
        try first.save(value, password: "one")
        XCTAssertTrue(initial === second.sessions.session)
        XCTAssertTrue(initial.configuration.proxyConfigurations.isEmpty)
        let before = first.sessions.session
        try second.save(value, password: "two")
        XCTAssertTrue(before === first.sessions.session)
        XCTAssertFalse(before === second.sessions.session)
        XCTAssertEqual(first.savedPassword, "one")
        XCTAssertEqual(second.savedPassword, "two")
    }

    func testSearchsOwnRequestsCarryTheProxyAndOneSessionIsReused() throws {
        let (defaults, suite) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let proxy = makeProxy(defaults)
        defer { try? proxy.save(ProxySettingsValue(mode: .system), password: "") }

        let before = URLSessionConfiguration.ephemeral
        proxy.sessions.stamp(before)
        XCTAssertTrue(before.proxyConfigurations.isEmpty)

        try proxy.save(ProxySettingsValue(mode: .socks5, host: "127.0.0.1", port: "1080"), password: "")
        let after = URLSessionConfiguration.ephemeral
        proxy.sessions.stamp(after)
        XCTAssertEqual(after.proxyConfigurations.count, 1)

        // The session standing in for URLSession.shared is made once and kept
        // until the proxy changes, so a favicon doesn't open a new one each time.
        let first = proxy.sessions.session
        XCTAssertTrue(first === proxy.sessions.session)
        try proxy.save(ProxySettingsValue(mode: .http, host: "127.0.0.1", port: "7890"), password: "")
        XCTAssertFalse(first === proxy.sessions.session)

        // The password alone changing is the case a session kept by what the
        // proxy says about itself would miss: two credentials, one and the
        // same description, and the old session goes on sending the old one.
        let named = ProxySettingsValue(mode: .http, host: "127.0.0.1", port: "7890", username: "me")
        try proxy.save(named, password: "one")
        let withOne = proxy.sessions.session
        try proxy.save(named, password: "two")
        XCTAssertFalse(withOne === proxy.sessions.session)
    }

    /// An extension's proxy is for its own profile's pages, and a private
    /// tab's only once it is let in. Search's own requests (updates, the Web
    /// Store, the AI add-on) never take it: they follow Settings alone.
    func testAnExtensionsProxyIsItsProfilesAndNeverSearchsOwn() throws {
        let (defaults, suite) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let proxy = makeProxy(defaults, separate: true)
        let mine = UUID(), theirs = UUID()
        let set = ["mode": "fixed_servers", "rules": ["singleProxy": ["host": "p.example", "port": 8080]]] as NSDictionary
        let owner = Controller()
        proxy.follow("x", named: "X", set: set, private: false, in: mine, owner: owner)
        defer { proxy.follow(nil, named: nil, set: nil, private: false, in: mine) }

        XCTAssertNotNil(proxy.effective(for: mine))
        XCTAssertNil(proxy.effective(for: theirs), "another profile's pages")
        XCTAssertNil(proxy.effective(for: mine, private: true), "a private tab, not let in")
        let own = URLSessionConfiguration.ephemeral
        proxy.sessions.stamp(own)
        XCTAssertTrue(own.proxyConfigurations.isEmpty, "Search's own requests")

        let myStore = WKWebsiteDataStore(forIdentifier: UUID())
        let theirStore = WKWebsiteDataStore(forIdentifier: UUID())
        let myPrivate = WKWebsiteDataStore.nonPersistent()
        proxy.attach(myStore, profile: mine)
        proxy.attach(theirStore, profile: theirs)
        proxy.attach(myPrivate, profile: mine, private: true)
        XCTAssertEqual(myStore.proxyConfigurations.count, 1)
        XCTAssertTrue(theirStore.proxyConfigurations.isEmpty)
        XCTAssertTrue(myPrivate.proxyConfigurations.isEmpty)

        proxy.follow("x", named: "X", set: set, private: true, in: mine, owner: owner)
        XCTAssertEqual(myPrivate.proxyConfigurations.count, 1, "let in")
        XCTAssertTrue(theirStore.proxyConfigurations.isEmpty)

        // The proxy typed here wins everywhere, Search's own requests included.
        try proxy.save(ProxySettingsValue(mode: .http, host: "127.0.0.1", port: "7890"), password: "")
        defer { try? proxy.save(ProxySettingsValue(mode: .system), password: "") }
        XCTAssertNotNil(proxy.effective(for: theirs))
        let typed = URLSessionConfiguration.ephemeral
        proxy.sessions.stamp(typed)
        XCTAssertEqual(typed.proxyConfigurations.count, 1)
        XCTAssertTrue(owner.said.isEmpty, "the relay started")
    }

    /// A profile deleted takes its extension's relay with it; another
    /// profile's is left as it was.
    func testADeletedProfilesRelayStops() throws {
        let (defaults, suite) = try settings()
        defer { defaults.removePersistentDomain(forName: suite) }
        let proxy = makeProxy(defaults, separate: true)
        let gone = UUID(), kept = UUID()
        let set = ["mode": "fixed_servers", "rules": ["singleProxy": ["host": "p.example", "port": 8080]]] as NSDictionary
        proxy.follow("x", named: "X", set: set, private: true, in: gone)
        proxy.follow("y", named: "Y", set: set, private: false, in: kept)
        defer { proxy.follow(nil, named: nil, set: nil, private: false, in: kept) }
        XCTAssertNotNil(proxy.effective(for: gone))
        proxy.forget(profile: gone)
        XCTAssertNil(proxy.effective(for: gone))
        XCTAssertNil(proxy.effective(for: gone, private: true))
        XCTAssertNil(proxy.names[gone])
        XCTAssertNotNil(proxy.effective(for: kept))
    }
}
