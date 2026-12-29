import Combine
import WebKit
import XCTest
@testable import Search

/// Every fixture has a separate preferences domain, profile directory,
/// file root and set of providers. Constructing one must never start a
/// production watcher, read a system credential or restore a real session.
@MainActor
extension XCTestCase {
    func isolatedApplication() -> AppDependencies {
        let id = UUID().uuidString
        let domain = "windows-\(id)"
        let store = UserDefaults(suiteName: domain)!
        // A local socket address has room for only 104 bytes.
        let folder = TestWorld.home.appendingPathComponent(id, isDirectory: true)
        let prefs = Preferences(store: store, environment: .isolated(in: folder))
        let connections = TestPageConnections()
        let panels = SidePanelPages()
        let shortcuts = ShortcutStore(settings: store)
        let notifications = SiteNotifications()
        let dev = DevMode(store: store)
        let media = MediaKeysKeeper(watching: false)
        let apple = ApplePasswords(makeLink: { StandInLink() }, prefs: prefs, entitled: false)
        let keys = TestPasskeys()
        let signIn = SignInServices(passwords: EmptyPasswords(), library: EmptyPasswords(),
                                    apple: apple, passkeys: keys)
        let directory = ProfileFixture([.first()], settings: store).make()
        addTeardownBlock { @MainActor in
            store.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        return AppDependencies(
            preferences: prefs,
            curtain: Curtain(file: folder.appendingPathComponent("hidden.json")),
            floater: Search.Float(), fetches: Fetches(lists: DownloadDirectory(folder: folder)),
            agentAccess: AgentAccess(folder: folder.appendingPathComponent("Agent"), vault: MemoryVault()),
            connections: connections,
            loading: PageLoading(signIns: EmptySignIns(), shield: Shield(store: nil, settings: store), dev: { dev }),
            display: PageDisplay(appearance: Dusk(settings: store),
                                 styles: SiteStyles(file: folder.appendingPathComponent("styles.json")),
                                 scripts: UserScripts(folder: folder.appendingPathComponent("Scripts")),
                                 icons: Favicons(folder: folder.appendingPathComponent("icons")),
                                 articles: ArticleRenderer()),
            permissions: WebPermissions(trust: TrustAnswers(), certificates: ClientCertificates(source: EmptyCertificates()),
                                        portal: CaptivePortal(), notifications: { notifications }),
            tools: WindowTools(panels: { panels }, shortcuts: { shortcuts }, contacts: { EmptyContacts() }),
            capture: WebCaptureEvents(),
            handlers: PageHandlers(drafts: PageDrafts(), ambient: YouTubeAmbient(), mediaKeys: { media }),
            passkeys: keys,
            fileTransfers: TransferServices(store: store, imports: FileImports(), exports: FileExports()),
            signIn: { signIn },
            search: SearchProviders(address: { AddressWorker() }, find: { PageFind() }, otherDevices: { _ in [] }),
            directory: directory,
            launch: .init()
        )
    }
}

@MainActor
final class TestPageConnections: NSObject, PageConnections, WKURLSchemeHandler {
    private(set) var proxies = [ObjectIdentifier: UUID]()
    private(set) var attached = Set<ObjectIdentifier>()
    func proxy(_ store: WKWebsiteDataStore, profile: UUID) { proxies[ObjectIdentifier(store)] = profile }
    func notifications(_ store: WKWebsiteDataStore) { attached.insert(ObjectIdentifier(store)) }
    func extensions(_ config: WKWebViewConfiguration, profile: UUID, shy: Bool) {}
    var servers: any WKURLSchemeHandler { self }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        task.didFailWithError(URLError(.notConnectedToInternet))
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

private struct EmptyContacts: ContactOffering {
    func reload() async -> Bool { false }
    func offers(for kind: String) -> [MeCard.Offer] { [] }
}

private struct EmptySignIns: PageSignIns {
    func beforeLoad(in store: WKWebsiteDataStore) -> AnyPublisher<Void, Never> { Just(()).eraseToAnyPublisher() }
}

private struct EmptyCertificates: ClientCertificateSource {
    func query() -> any ClientCertificateQuery { Query() }
    private actor Query: ClientCertificateQuery {
        func find(in space: URLProtectionSpace) -> ClientCertificateOffer { .choices([]) }
        func credential(for certificate: Data) -> URLCredential? { nil }
    }
}

@MainActor
private final class TestPasskeys: PasskeyHandling {
    func perform(_ body: [String: Any], from caller: Passkeys.Caller) -> AnyPublisher<[String: Any], Never> {
        Just(["handled": false]).eraseToAnyPublisher()
    }
    func cancel(token: String?) {}
    func forget(_ web: WKWebView) {}
    func offered(in web: WKWebView?) -> [Passkeys.Offered] { [] }
    func sign(in web: WKWebView, with id: Data) { XCTFail("No passkeys in this fixture") }
}

struct EmptyPasswords: PasswordAccess, PasswordLibrary {
    func accounts(_ host: String, _ wide: Bool) -> [Kept] { [] }
    func ask(_ host: String, _ shy: Bool) -> AnyPublisher<Bool, Never> { Just(false).eraseToAnyPublisher() }
    func login(_ kept: Kept) -> Login? { nil }
    func touch(_ kept: Kept) {}
    func all() -> [Kept] { [] }
    func save(_ login: Login) -> Bool { false }
    func exact(_ host: String) -> [Kept] { [] }
    func touch(_ login: Login) {}
    func forget(_ login: Kept) -> Bool { false }
    func secret(of login: Kept) -> String? { nil }
    func isNever(_ host: String) -> Bool { false }
    func exclude(_ hosts: Set<String>) {}
    func prove(_ reason: String) -> AnyPublisher<Bool, Never> { Just(false).eraseToAnyPublisher() }
    func take(csv: String, control: ImportFile.Control) -> (kept: Int, skipped: Int) { (0, 0) }
    func remembered(in space: HTTPAuthSpace) -> Kept? { nil }
    func credential(for space: HTTPAuthSpace) -> HTTPAuthCredential? { nil }
    func submit(_ credential: HTTPAuthCredential, for space: HTTPAuthSpace, remember: Bool, remembered: String?) -> Bool { false }
}
