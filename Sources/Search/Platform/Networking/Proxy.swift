import Network
import SwiftUI
import WebKit

// Settings › Privacy › Proxy, off unless turned on: an HTTP CONNECT or SOCKS5
// proxy that everything Search fetches goes through, pages and the browser's
// own requests alike. A proxy that only covered pages would be worse than
// none, since the address of every site you open would still be read by
// whoever you were avoiding, through a favicon or a search suggestion.
//
// So the configuration is kept in one place and stamped on both halves: each
// WKWebsiteDataStore as it is made (pages), and every URLSession Search makes
// itself (favicons, Copy Image, suggestions, extensions, the Web Store, the
// AI add-on, the updater). This Mac and .local names are left direct, or a
// proxy would cut you off from them. A router or NAS reached by its address
// (192.168.…) goes through the proxy like any other address.
//
// The password is the one secret here. It lives in the data-protection
// keychain under Search's own item, as AIKeys does, is read only when a proxy
// with a username is set, and is deleted when the proxy is turned off.

struct ProxySettingsValue: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable, Identifiable {
        case system, http, socks5
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: return "Off, or the Mac's own"
            case .http: return "HTTP"
            case .socks5: return "SOCKS5"
            }
        }
    }

    var mode: Mode = .system
    var host = ""
    var port = ""
    var username = ""

    /// Kept direct whatever the proxy says: this Mac and .local (Bonjour)
    /// names. A proxy that swallowed these would leave a local server or a
    /// Bonjour name unreachable while it was on, which
    /// looks like the browser being broken rather than the proxy working.
    static let direct = ["localhost", "127.0.0.1", "::1", "local"]

    /// The host as typed, in the form NWEndpoint wants. An IPv6 address is
    /// written in brackets in an address bar but bare here, and a port
    /// smuggled into this field ("localhost:8080") used to pass every check
    /// and then resolve to nothing at all, so a colon is refused unless what
    /// it is part of really is an IPv6 address.
    var bare: String? {
        var text = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }),
              !text.contains("://"), !text.contains("/"), !text.contains("@")
        else { return nil }
        if text.contains(":"), IPv6Address(text) == nil { return nil }
        return text
    }

    /// What Settings says under the fields, or nil when it is ready to save.
    var validation: String? {
        guard mode != .system else { return nil }
        guard bare != nil else {
            return "Enter a host name or IP address on its own, without a scheme, a port or a path."
        }
        guard let number = UInt16(port), number > 0 else { return "Enter a port from 1 to 65535." }
        return nil
    }

    /// Nil when nothing should be proxied, which is also what a half-filled
    /// setting gives: a proxy is either whole and used, or absent.
    func configuration(password: String) -> ProxyConfiguration? {
        guard mode != .system, validation == nil,
              let host = bare, let number = UInt16(port), let port = NWEndpoint.Port(rawValue: number)
        else { return nil }
        let endpoint = NWEndpoint.hostPort(host: .init(host), port: port)
        var proxy = mode == .http
            ? ProxyConfiguration(httpCONNECTProxy: endpoint)
            : ProxyConfiguration(socksv5Proxy: endpoint)
        // A proxy that cannot be reached must fail, not quietly send the
        // request straight out: whoever turned it on did so to be sure.
        proxy.allowFailover = false
        // Honoured by WebKit's stores and by the sessions Search makes
        // itself: a local address is reached with a proxy on even when the
        // proxy itself is dead, and a host off the list is not. Measured,
        // because the setter never reads back (it answers [] whatever it is
        // given), so the list cannot be checked in a unit test.
        proxy.excludedDomains = Self.direct
        if !username.isEmpty { proxy.applyCredential(username: username, password: password) }
        return proxy
    }
}

/// Process entry points used by the installed app's network adapters.
/// A test proxy owns a separate set of sessions and credentials.
enum ProxyNetwork {
    static let sessions = ProxySessions()
    static var session: URLSession { sessions.session }

    static func stamp(_ configuration: URLSessionConfiguration) {
        sessions.stamp(configuration)
    }

    static func kept(_ purpose: String, make: () -> URLSession) -> URLSession {
        sessions.kept(purpose, make: make)
    }

    /// For what a page or an extension fetches: the way that profile's pages
    /// go, an extension's proxy included, and a private tab's only when the
    /// extension is let in. What Search fetches for itself takes `stamp(_:)`,
    /// the proxy in Settings alone.
    @MainActor static func stamp(_ configuration: URLSessionConfiguration, for profile: UUID, private inPrivate: Bool = false) {
        stamp(configuration)
        configuration.proxyConfigurations = [BrowserProxy.shared.effective(for: profile, private: inPrivate)].compactMap { $0 }
    }

    /// The way a page with this store goes: its profile, and whether private.
    @MainActor static func stamp(_ configuration: URLSessionConfiguration, like store: WKWebsiteDataStore) {
        let place = BrowserProxy.shared.place(of: store)
        stamp(configuration, for: place?.profile ?? Profile.personalID, private: place?.inPrivate ?? false)
    }

    /// A kept session for pages of one profile, private or not; `make`
    /// stamps its configuration with `stamp(_:for:private:)`.
    @MainActor static func kept(_ purpose: String, for profile: UUID, private inPrivate: Bool = false,
                                make: () -> URLSession) -> URLSession {
        kept("\(purpose) \(BrowserProxy.shared.owner(of: profile).uuidString)\(inPrivate ? " private" : "")", make: make)
    }
}

/// Settings' side of it, and what the stores are given.
@MainActor
final class BrowserProxy: ObservableObject {
    static let shared = BrowserProxy(defaults: Store.settings, passwords: ProxySecret(),
                                     sessions: ProxyNetwork.sessions, separateProfiles: Shared.separateExtensions)

    @Published private(set) var value: ProxySettingsValue
    private var password: String
    private let defaults: UserDefaults
    private let passwords: any ProxyPasswordStore
    let sessions: ProxySessions
    private let separateProfiles: Bool
    /// Every store the proxy has been put on, weakly, with the profile it
    /// is in and whether it is a private tab's: a private tab's store is
    /// nobody else's and must not be kept alive past the tab, and a space's
    /// store is held by Spaces. WebsiteStores.all is not enough on its own,
    /// since a private tab's is left out of it on purpose.
    private let stores = NSMapTable<WKWebsiteDataStore, Place>.weakToStrongObjects()
    private static let key = "network.proxy"

    final class Place {
        let profile: UUID
        let inPrivate: Bool
        init(_ profile: UUID, _ inPrivate: Bool) { self.profile = profile; self.inPrivate = inPrivate }
    }

    /// An extension holding the proxy in one profile, and its relay.
    private final class Held {
        var id: String
        var value: NSObject?
        var goesPrivate: Bool
        let relay: ExtensionProxyRelay
        var port: UInt16?
        init(id: String, value: NSObject?, goesPrivate: Bool, relay: ExtensionProxyRelay) {
            self.id = id; self.value = value; self.goesPrivate = goesPrivate; self.relay = relay
        }
    }

    /// By the profile whose extensions they are: Personal's alone while
    /// profiles share their extensions. One profile's extension never
    /// drives another's stores.
    private var held: [UUID: Held] = [:]
    /// The name of the extension in control, by the same profile.
    @Published private(set) var names: [UUID: String] = [:]

    init(defaults: UserDefaults, passwords: any ProxyPasswordStore, sessions: ProxySessions, separateProfiles: Bool) {
        self.defaults = defaults
        self.passwords = passwords
        self.sessions = sessions
        self.separateProfiles = separateProfiles
        let value = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(ProxySettingsValue.self, from: $0) } ?? .init()
        self.value = value
        // The keychain is asked only for a proxy that names a user.
        self.password = value.mode != .system && !value.username.isEmpty ? passwords.read() : ""
        sessions.keep(value.configuration(password: self.password))
    }

    /// Whose extensions a profile's pages follow: its own when profiles
    /// keep their own, Personal's otherwise.
    func owner(of profile: UUID) -> UUID { separateProfiles ? profile : Profile.personalID }

    /// The proxy set here, else the relay while an extension of the profile
    /// holds it. A private tab gets the relay only if the extension is let
    /// in, as in Chrome.
    func effective(for profile: UUID, private inPrivate: Bool = false) -> ProxyConfiguration? {
        if let mine = value.configuration(password: password) { return mine }
        guard let held = held[owner(of: profile)], !inPrivate || held.goesPrivate else { return nil }
        // Port 1, which refuses, until the relay listens: fail closed.
        let port = held.port.flatMap { NWEndpoint.Port(rawValue: $0) } ?? 1
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))
        proxy.applyCredential(username: ExtensionProxyRelay.username,
                              password: inPrivate ? held.relay.privateSecret : held.relay.secret)
        proxy.allowFailover = false
        proxy.excludedDomains = ProxySettingsValue.direct
        return proxy
    }

    /// Where a store was put: its profile, and whether it is a private tab's.
    func place(of store: WKWebsiteDataStore) -> Place? { stores.object(forKey: store) }

    private func apply() {
        // Search's own requests follow Settings alone, never an extension.
        sessions.keep(value.configuration(password: password))
        for case let store as WKWebsiteDataStore in stores.keyEnumerator() {
            guard let place = stores.object(forKey: store) else { continue }
            Self.put([effective(for: place.profile, private: place.inPrivate)].compactMap { $0 }, on: store)
        }
    }

    /// Even an empty list starts WebKit's network process (see attach), so a
    /// store with no proxy, given none, is left alone.
    private static func put(_ configurations: [ProxyConfiguration], on store: WKWebsiteDataStore) {
        guard !configurations.isEmpty || !store.proxyConfigurations.isEmpty else { return }
        store.proxyConfigurations = configurations
    }

    /// The extension, on, installed last of those that set a proxy Search
    /// can follow, as Chrome gives the proxy to the most recently installed.
    @available(macOS 15.4, *)
    static func controller(in owner: Extensions) -> String? {
        owner.installed.last { item in
            guard item.enabled, Self.allowed(item), let set = owner.settings(for: item.id)["proxy.settings"] else { return false }
            return (try? ExtensionProxyRules.read(set)) != nil
        }?.id
    }

    /// Whether "proxy" was among what its user said yes to. One added before
    /// Search asked has its setting kept, and not followed.
    nonisolated static func allowed(_ item: Installed) -> Bool {
        item.permissions.contains("search:proxy")
    }

    /// Being asked now, so a second change doesn't ask twice.
    private var askingAboutProxy: Set<String> = []

    /// Those whose user said no: asked once, never again until removed.
    nonisolated private static let declinedKey = "extensions.proxy.declined"

    nonisolated static func declined(_ id: String, in defaults: UserDefaults = Store.settings) -> Bool {
        defaults.stringArray(forKey: declinedKey)?.contains(id) == true
    }

    nonisolated static func decline(_ id: String, in defaults: UserDefaults = Store.settings) {
        var ids = defaults.stringArray(forKey: declinedKey) ?? []
        if !ids.contains(id) { ids.append(id) }
        defaults.set(ids, forKey: declinedKey)
    }

    /// A removed extension, added again, is asked at install like any other.
    nonisolated static func forgetDeclined(_ id: String, in defaults: UserDefaults = Store.settings) {
        let ids = (defaults.stringArray(forKey: declinedKey) ?? []).filter { $0 != id }
        if ids.isEmpty { defaults.removeObject(forKey: declinedKey) } else { defaults.set(ids, forKey: declinedKey) }
    }

    /// Asks about an extension that set a proxy before Search asked about it.
    @available(macOS 15.4, *)
    private func askAboutProxy(_ owner: Extensions) {
        let waiting = owner.installed.filter { item in
            guard item.enabled, !Self.allowed(item), !askingAboutProxy.contains(owner.scoped(item.id)), !Self.declined(item.id, in: owner.defaults),
                  let set = owner.settings(for: item.id)["proxy.settings"] else { return false }
            return (try? ExtensionProxyRules.read(set)) != nil
        }
        for item in waiting {
            askingAboutProxy.insert(owner.scoped(item.id))
            Task { @MainActor [weak owner] in
                guard let owner else { return }
                let yes = await owner.ask(proxy: item.name, id: item.id)
                BrowserProxy.shared.askingAboutProxy.remove(owner.scoped(item.id))
                guard yes else { Self.decline(item.id, in: owner.defaults); return }
                owner.allowProxy(item.id)
                BrowserProxy.shared.extensionsChanged(owner)
            }
        }
    }

    /// When an extension sets or clears the proxy, is turned on or off, or
    /// goes. Only this owner's profile is touched.
    @available(macOS 15.4, *)
    func extensionsChanged(_ owner: Extensions) {
        askAboutProxy(owner)
        let holder = Self.controller(in: owner)
        follow(holder, named: owner.installed.first { $0.id == holder }?.name,
               set: holder.flatMap { owner.settings(for: $0)["proxy.settings"] } as? NSObject,
               private: holder.flatMap { owner.contexts[$0] }.map(owner.mayGoPrivate) ?? false,
               in: owner.profile, say: { [weak owner] in (owner?.browser ?? Shared.windows.front)?.announce($0) },
               signIn: { [weak owner] challenge, holder in
                   await ExtensionProxyAuth.ask(challenge, controller: holder, in: owner)
               })
    }

    /// What a profile's extension in control set, or nil when none is.
    /// `signIn` asks the profile's extensions when a proxy wants a sign-in,
    /// the one in control (by id) first.
    func follow(_ holder: String?, named name: String?, set: NSObject?, private goes: Bool, in profile: UUID,
                say: @escaping @MainActor (String) -> Void,
                signIn: @escaping @MainActor @Sendable (ProxyChallenge, String) async -> ProxyCredentials? = { _, _ in nil }) {
        let was = held[profile]
        // Nothing held before and nothing now is no change either.
        if was?.id == holder, was?.value == set, was?.goesPrivate == goes { return }
        names[profile] = name
        guard let holder, let rules = try? ExtensionProxyRules.read(set) else {
            was?.relay.stop()
            held[profile] = nil
            apply()
            return
        }
        if let was {
            if was.id != holder { was.relay.forgetSignIns() }
            was.id = holder
            was.value = set
            was.goesPrivate = goes
            was.relay.rules = rules
            was.relay.privateLetIn = goes
            apply()
            return
        }
        // Whoever is in control when the proxy asks, not when the relay
        // was made: another extension may have taken over since.
        let made = ExtensionProxyRelay { [weak self] challenge in
            guard let holder = await self?.held[profile]?.id else { return nil }
            return await signIn(challenge, holder)
        }
        made.rules = rules
        made.privateLetIn = goes
        held[profile] = Held(id: holder, value: set, goesPrivate: goes, relay: made)
        apply()
        made.start { [weak self] port in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let now = self.held[profile], now.relay === made else { return }
                    guard let port else {
                        // Still port 1, failing closed; said once, for this relay.
                        say("\(self.names[profile] ?? "An extension")'s proxy couldn't start, so pages won't load until it's turned off")
                        return
                    }
                    now.port = port
                    self.apply()
                }
            }
        }
    }

    /// A profile deleted: its relay goes with it.
    func forget(profile: UUID) {
        held.removeValue(forKey: profile)?.relay.stop()
        names[profile] = nil
    }

    /// Called where a store is made, not where one is read: the personal store
    /// hands out WebKit's default store on every read, and attaching there
    /// meant hopping to the main actor inside a getter that is read off it.
    ///
    /// With no proxy, a store is left as WebKit makes it, with none: setting
    /// even an empty list starts WebKit's network process, and Search at
    /// rest on a new tab ran it for nothing (5.7 MB). `save` still reaches
    /// every store attached here.
    func attach(_ store: WKWebsiteDataStore, profile: UUID, private inPrivate: Bool = false) {
        guard stores.object(forKey: store) == nil else { return }
        stores.setObject(Place(profile, inPrivate), forKey: store)
        Self.put([effective(for: profile, private: inPrivate)].compactMap { $0 }, on: store)
    }

    func save(_ proposed: ProxySettingsValue, password: String) throws {
        if let message = proposed.validation {
            throw NSError(domain: "SearchProxy", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        let secret = proposed.mode == .system || proposed.username.isEmpty ? "" : password
        // The secret first: a keychain that refuses leaves the proxy as it
        // was rather than running with a password it cannot keep.
        if proposed.mode == .system { passwords.forget() } else { try passwords.write(secret) }
        defaults.set(try JSONEncoder().encode(proposed), forKey: Self.key)
        self.password = secret
        value = proposed
        apply()
    }

    var savedPassword: String { password }
}

/// Settings › Privacy › Proxy. Built on the pane in #510 (@standby2025),
/// with the review's two lines added: what actually goes through it, and
/// that a password reaches a proxy in the clear.
struct ProxySettings: View {
    @ObservedObject private var proxy = BrowserProxy.shared
    @State private var draft = BrowserProxy.shared.value
    @State private var password = BrowserProxy.shared.savedPassword
    @State private var message: String?

    private var note: String {
        """
        What Search fetches goes through it: pages, favicons, search \
        suggestions, copied pictures, extensions and the Web Store, the AI \
        add-on and Search's own updates. A video call is the exception: \
        WebRTC sends its own traffic over UDP, which a proxy tunnel doesn't \
        carry, so a call can still show a site your address. This Mac and \
        .local names stay direct, so a local server still opens; a router \
        or NAS reached by its address goes through the proxy. A proxy that \
        can't be reached fails \
        rather than going direct.
        """
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Line("Send everything through a proxy", draft.mode != .system ? note
                 : proxy.names[proxy.owner(of: Shared.windows.front?.profileID ?? Profile.personalID)].map { "Off: \($0) sets the proxy for pages and extensions, as an extension can; Search's own requests, such as its updates and the Web Store, follow the Mac's settings. A video call goes around it: WebRTC sends its own traffic over UDP, so a call can still show a site your address. Turning one on here takes over from it." }
                 ?? "Off: Search follows the Mac's own network settings.") {
                Picker("Proxy", selection: $draft.mode) {
                    ForEach(ProxySettingsValue.Mode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 180)
            }
            if draft.mode != .system {
                Rule()
                TextField("Host, such as 127.0.0.1", text: $draft.host)
                TextField("Port, such as 7890", text: $draft.port)
                TextField("User name, if the proxy asks for one", text: $draft.username)
                SecureField("Password, if the proxy asks for one", text: $password)
                small(draft.mode == .http
                    ? "HTTP proxies are reached with CONNECT, so the proxy has to allow tunnelling."
                    : "SOCKS5, as an SSH tunnel or a local client offers.")
                if !draft.username.isEmpty {
                    small("The user name and password are sent to the proxy as they are, which anyone between this Mac and the proxy can read. For a proxy that isn't on this Mac or your own network, prefer one that needs no password. The password itself is kept in the keychain, and removed when the proxy is turned off.")
                }
            }
            if let validation = draft.validation { small(validation) }
            HStack(spacing: 10) {
                Pill("Apply", filled: true) {
                    do {
                        try proxy.save(draft, password: password)
                        message = draft.mode == .system ? "Proxy turned off." : "Proxy applied. Reload a page to fetch it through the proxy."
                    } catch {
                        message = error.localizedDescription
                    }
                }
                .disabled(draft.validation != nil)
                if let message { small(message) }
            }
        }
        .textFieldStyle(.roundedBorder)
        .onChange(of: proxy.value) { _, saved in
            draft = saved
            password = proxy.savedPassword
        }
    }

    private func small(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
