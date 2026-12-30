import Combine
import MediaKeyRouting
import NativeMessaging
import SitePermissions
import TransientPreferences
import UniformTypeIdentifiers
import WebKit
import XCTest
@testable import Search

@MainActor
final class TestSiteCertificates: SiteCertificates {
    var trusted = false
    private(set) weak var presentedIn: NSWindow?

    func isTrusted(_ trust: SecTrust) async -> Bool { trusted }
    func show(_ trust: SecTrust, in window: NSWindow) { presentedIn = window }
}

@MainActor
final class TestLinkSharing: LinkSharing {
    private(set) var requests = [[URL]]()
    private(set) weak var source: NSView?
    private(set) var edge: NSRectEdge?

    func present(_ links: [URL], relativeTo anchor: NSRect, of view: NSView, edge: NSRectEdge) {
        requests.append(links)
        source = view
        self.edge = edge
    }
}

@MainActor
final class TestLauncherShortcut: LauncherShortcut {
    private let presses = PassthroughSubject<Void, Never>()
    var pressed: AnyPublisher<Void, Never> { presses.eraseToAnyPublisher() }
    private(set) var isSet = false
    func set(code: UInt16, modifiers: UInt32) -> OSStatus { isSet = true; return 0 }
    func clear() { isSet = false }
    func fire() { presses.send(()) }
}

@MainActor
private final class TestApproval: SwitchApproval {
    private(set) var given = false
    func grant() { given = true }
    func revoke() { given = false }
}

/// Plug-in bundles also get their own store. Tests that check disk persistence
/// explicitly opt into the macOS suite adapter in their own setup.
@MainActor
final class TestPackagePreferences: PackagePreferences {
    private var stores: [String: UserDefaults] = [:]

    func open(_ name: String) -> UserDefaults {
        if let existing = stores[name] { return existing }
        let store = MemoryDefaults()
        stores[name] = store
        return store
    }

    func remove(_ name: String) {
        guard let removed = stores.removeValue(forKey: name) else { return }
        for key in removed.dictionaryRepresentation().keys { removed.removeObject(forKey: key) }
    }
}

/// Every fixture has separate preferences, a profile directory,
/// file root and set of providers. Constructing one must never start a
/// production watcher, read a system credential or restore a real session.
@MainActor
extension XCTestCase {
    func isolatedApplication(in root: URL? = nil, deletion: (any ProfileDeleting)? = nil,
                             profiles: TestProfiles = .memory,
                             packagePreferences: any PackagePreferences = TestPackagePreferences(),
                             extensionRequests: any ExtensionRequests = OfflineExtensions()) -> AppDependencies {
        let id = UUID().uuidString
        let domain = "windows-\(id)"
        let store = MemoryDefaults()
        // A local socket address has room for only 104 bytes.
        let folder = root ?? TestWorld.home.appendingPathComponent(id, isDirectory: true)
        let library = TestLibrary(in: folder, settings: store)
        let writer = library.writer
        let directory = profiles.make(library: library, deletion: deletion)
        let prefs = Preferences(store: store, environment: .isolated(in: folder, profiles: directory.profiles))
        let connections = TestPageConnections()
        let transports = ProxySessions()
        let clipboard = TestClipboard()
        let devices = TestExtensionDevices(clipboard: clipboard)
        let extensions = TestExtensions(folder: folder, settings: store, requests: extensionRequests, sessions: transports)
        let shortcuts = ShortcutStore(settings: store)
        let notifications = SiteNotifications(preferences: prefs, windows: nil, deliver: false)
        let dev = DevMode(preferences: prefs)
        let packages = DevToolsPackages(settings: store, sessions: transports, clipboard: clipboard,
                                        folder: folder, suiteBase: domain, packagePreferences: packagePreferences,
                                        temporary: folder.appendingPathComponent("Temporary", isDirectory: true))
        let media = MediaKeysKeeper(activity: Just(false).eraseToAnyPublisher(),
                                    preference: prefs.$keepsMediaKeys.eraseToAnyPublisher(), clock: TestMediaKeyClock())
        let apple = ApplePasswords(helper: StandInLink(), policy: prefs)
        addTeardownBlock { @MainActor in
            writer.drain()
            extensions.clear()
            clipboard.clear()
            try? FileManager.default.removeItem(at: folder)
        }
        let sessions = WebsiteSessions(settings: store, directory: directory, folder: folder,
                                        responses: transports.responses, policy: EmptyCookiePolicy(), observeInput: false)
        // Stop pending cookie work without extending the sharing policy
        // and its entire profile directory to the end of the test.
        addTeardownBlock { @MainActor [cookies = sessions.cookies] in cookies.stop() }
        let blocking = PageBlocking(store: nil, settings: store, cache: folder.appendingPathComponent("Filters"),
                                    downloads: OfflineFilters(), sites: .init())
        let processes = PageProcesses.isolated()
        let desktop = TestDesktopActivity()
        let pages = PageDependencies(
            input: PageInput(physical: false, motion: prefs.motion, events: desktop.appEvents), processes: processes,
            pictures: SleepingPictures(root: folder.appendingPathComponent("Sleeping", isDirectory: true)),
            retries: PageRetries(paths: Empty().eraseToAnyPublisher(), probe: .init()),
            learnedSites: LearnedSites(file: folder.appendingPathComponent("search-sites.json"), writer: writer,
                                       descriptions: OfflineDescriptions()),
            clipboard: clipboard, connections: connections,
            extensionStorage: extensions, extensionDevices: devices,
            memory: PageMemoryInput(ticks: Empty().eraseToAnyPublisher(), meter: NoProcessSamples()),
            sessions: sessions,
            loading: PageLoading(signIns: sessions.sharing, scripts: PageScriptCache(), blocking: blocking,
                                 dev: dev, packages: packages),
            display: PageDisplay(appearance: Dusk(settings: store, enabled: prefs.$darkensPages.eraseToAnyPublisher()),
                                 styles: SiteStyles(file: folder.appendingPathComponent("styles.json"),
                                                    fonts: SiteFonts(catalog: TestFonts())),
                                 scripts: UserScripts(folder: folder.appendingPathComponent("Scripts")),
                                 icons: Favicons(folder: folder.appendingPathComponent("icons")),
                                 articles: ArticleRenderer(), titleModel: NoTitles(), titleDelay: .zero, power: TestPagePower(),
                                 mediaActivity: ProcessActivity(source: TestActivity()),
                                 contrast: Just(false).eraseToAnyPublisher()),
            panels: SidePanelPages(preferences: prefs),
            observeCapture: false,
            translation: .markers,
            handlers: PageHandlers(drafts: PageDrafts(), ambient: YouTubeAmbient(hosts: blocking.shield.sites.youtubeHosts),
                                   mediaKeys: media,
                                   dialogs: PageDialogs(probe: .init()), paymentFrames: TestPaymentFrames())
        )
        let owner = ProbeOwner()
        let locks = Empty<Void, Never>(completeImmediately: false).eraseToAnyPublisher()
        let protection = PasswordProtection(settings: store, owner: owner, locks: locks)
        let cards = CardKeeper(shelf: MemoryShelf(), proof: CardProof(owner: owner, locks: locks), settings: store)
        let tools = WindowTools(
            curtain: Curtain(file: folder.appendingPathComponent("hidden.json")),
            floater: Search.Float(settings: store, motion: prefs.motion, flicks: prefs.$floatFlicks, minimizes: prefs.$floatMinimizes),
                fetches: Fetches(lists: DownloadDirectory(folder: folder, writer: writer), picker: TestDownloadPicker(), processes: processes),
            assistance: PageAssistance(settings: store, folder: folder, sessions: transports, temporaryKeys: true),
            screenshots: Screenshots(destination: .probe(in: store)),
            captures: PageCaptures(clipboard: clipboard, probeFolder: folder),
            menuProbe: MenuProbe(), shortcuts: shortcuts, launcherKey: TestLauncherShortcut(),
            defaults: TestDefaultApplications(), routes: TestApplicationRoutes(), sharing: TestLinkSharing(),
            contacts: EmptyContacts(), news: TestNews(),
            meetings: MeetingClock(reader: EmptyCalendar(), center: desktop.appEvents,
                                   workspace: desktop.workspaceEvents, preferences: prefs)
        )
        return AppDependencies(
            desktop: desktop,
            journals: WindowJournals(backups: library.backups, writer: writer),
            spotify: SpotifyPlayer(source: QuietSpotify(), sessions: nil),
            updater: Updater(settings: store, source: OfflineUpdates(), opener: nil), preferences: prefs, directory: directory,
            automation: AutomationAccess(
                agents: AgentAccess(folder: folder.appendingPathComponent("Agent"), vault: MemoryVault()),
                bench: BenchAccess(socket: folder.appendingPathComponent("bench.sock"), approval: TestApproval(),
                                   activity: ProcessActivity(source: TestActivity()))
            ),
            pages: pages,
            signIn: SignInProviders(protection: protection, cards: cards, passwords: EmptyPasswords(), library: EmptyPasswords(), importer: PasswordImport(),
                                    apple: apple, passkeys: TestPasskeys()),
            permissions: WebPermissions(choices: CaptureChoices(settings: store),
                                        trust: TrustAnswers(), certificates: ClientCertificates(source: EmptyCertificates()),
                                        siteCertificates: TestSiteCertificates(), portal: CaptivePortal(),
                                        notifications: notifications),
            tools: tools,
            fileTransfers: TransferServices(store: store,
                                            locations: .init(fixtures: folder.appendingPathComponent("Import", isDirectory: true)),
                                            imports: FileImports(reader: ImportFileReader(), archives: SearchArchiveReader()),
                                            exports: FileExports()),
            search: TestSearch(),
            sync: .isolated(root: folder),
            launch: .init()
        )
    }
}

@MainActor
final class TestPageConnections: NSObject, PageConnections, WKURLSchemeHandler {
    private(set) var prepared = false
    private(set) var interactions = [ObjectIdentifier]()
    func prepareNetwork() { prepared = true }
    func prepareOnFirstInput() {}
    func interacted(with page: WKWebView) { interactions.append(ObjectIdentifier(page)) }

    private(set) var proxies = [ObjectIdentifier: UUID]()
    private(set) var attached = Set<ObjectIdentifier>()
    private(set) var provided = Set<ObjectIdentifier>()
    func proxy(_ store: WKWebsiteDataStore, profile: UUID) { proxies[ObjectIdentifier(store)] = profile }
    func notifications(_ store: WKWebsiteDataStore) { attached.insert(ObjectIdentifier(store)) }
    func notifications(_ page: WKWebView) { provided.insert(ObjectIdentifier(page)) }
    var servers: any WKURLSchemeHandler { self }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        task.didFailWithError(URLError(.notConnectedToInternet))
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

@MainActor
final class TestPagePower: PagePower {
    let source = CurrentValueSubject<Bool, Never>(true)
    var connected: AnyPublisher<Bool, Never> { source.eraseToAnyPublisher() }
}

struct TestActivity: ActivitySource {
    func start() -> AnyCancellable { AnyCancellable {} }
}

struct TestFonts: SiteFontCatalog {
    func faces(_ names: Set<String>) -> [SiteFonts.Face] { [] }
}

private struct NoTitles: TabTitleModel {
    func answer(title: String, address: URL?) async -> String? { nil }
}

private final class EmptyCalendar: MeetingSource {
    var allowed: Bool { false }
    func ask() async -> Bool { false }
    func drop() {}
    func next(around now: Date, skipping: Set<String>) -> AnyPublisher<Meetings.Next?, Never> {
        Just(nil).eraseToAnyPublisher()
    }
    func calendars() -> AnyPublisher<[Meetings.CalendarInfo], Never> { Just([]).eraseToAnyPublisher() }
}

private struct EmptyContacts: ContactOffering {
    func ask() async -> Bool { false }
    func reload() async -> Bool { false }
    func offers(for kind: String) -> [MeCard.Offer] { [] }
}

private struct EmptyCookiePolicy: PageLoadPrerequisite {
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
final class TestPasskeys: PasskeyHandling {
    let securityKeysPossible: Bool

    init(securityKeys: Bool = false) { securityKeysPossible = securityKeys }

    let offerChanges = Empty<WKWebView, Never>().eraseToAnyPublisher()
    let permission = PasskeyPermission(source: nil)
    let activity = PasskeyActivity()
    func perform(_ body: [String: Any], from caller: Passkeys.Caller) -> AnyPublisher<[String: Any], Never> {
        Just(["handled": false]).eraseToAnyPublisher()
    }
    func cancel(token: String?) {}
    func forget(_ web: WKWebView) {}
    func offered(in web: WKWebView?) -> [Passkeys.Offered] { [] }
    func sign(in web: WKWebView, with id: Data) { XCTFail("No passkeys in this fixture") }
}

struct EmptyPasswords: PasswordLibrary {
    func all() -> [Kept] { [] }
    func save(_ login: Login) -> Bool { false }
    func exact(_ host: String) -> [Kept] { [] }
    func touch(_ login: Login) {}
    func forget(_ login: Kept) -> Bool { false }
    func secret(of login: Kept) -> String? { nil }
    @MainActor func isNever(_ host: String) -> Bool { false }
    @MainActor func exclude(_ hosts: Set<String>) {}
    @MainActor func prove(_ reason: String) -> AnyPublisher<Bool, Never> { Just(false).eraseToAnyPublisher() }
    func take(csv: String, control: ImportFile.Control) -> (kept: Int, skipped: Int) { (0, 0) }
    func remembered(in space: HTTPAuthSpace) -> Kept? { nil }
    func credential(for space: HTTPAuthSpace) -> HTTPAuthCredential? { nil }
    func submit(_ credential: HTTPAuthCredential, for space: HTTPAuthSpace, remember: Bool, remembered: String?) -> Bool { false }
}

extension EmptyPasswords: PasswordAccess {
    func accounts(_ host: String, _ wide: Bool) -> [Kept] { [] }
    func ask(_ host: String, _ shy: Bool) -> AnyPublisher<Bool, Never> { Just(false).eraseToAnyPublisher() }
    func login(_ kept: Kept) -> Login? { nil }
    func touch(_ kept: Kept) {}
}

private struct NoProcessSamples: PageMeasuring {
    func footprints(_ ids: Set<pid_t>) async -> [pid_t: UInt64] { [:] }
    func waitForExit(_ id: pid_t) async {}
}

/// A panel that never opens a real window. Each fixture records only
/// its own prompts, including reentrant requests while a panel is up.
@MainActor
final class TestDownloadPicker: DownloadPicking {
    enum Answer {
        case cancel
        case folder(URL)
        case delayed(URL, TimeInterval)
    }

    var answer: Answer = .cancel
    var writable: Bool?
    private(set) var requests: [String] = []
    let presented = PassthroughSubject<String, Never>()

    func canWrite(in folder: URL) -> Bool { writable ?? Browser.canWrite(in: folder) }

    func pick(_ name: String, in folder: URL) -> URL? {
        requests.append(name)
        presented.send(name)
        switch answer {
        case .cancel: return nil
        case .folder(let target): return target.appendingPathComponent(name)
        case let .delayed(file, wait):
            // Simulate a user still in the save panel while the test server hangs up.
            Thread.sleep(forTimeInterval: wait)
            return file
        }
    }
}

struct TestSearch: SearchProviders {
    var worker: (any AddressSearching)?
    func address() -> any AddressSearching { worker ?? AddressWorker() }
    func offers(for typed: String) -> [Suggestion] { [] }
}

@MainActor
final class TestBookmarkCopies: SyncBookmarkCopies {
    private(set) var losses = [Int]()
    func keep(_ roots: [Bookmark], lost: Int) throws { losses.append(lost) }
}

private struct TestComputer: SyncComputer {
    let name = "Test Mac"
    let fingerprint: String? = nil
}

private struct OfflineCloud: ICloudEngineFactory {
    func makeEngine(for owner: ICloudSync, state: Data?) -> any ICloudEngine {
        preconditionFailure("An unavailable account cannot create an engine")
    }
}

extension SyncEnvironment {
    static func isolated(root: URL) -> Self {
        Self(root: root, computer: TestComputer(), copies: TestBookmarkCopies(),
             notifications: NotificationCenter(), ticks: Empty().eraseToAnyPublisher(),
             folderWorker: FolderWorker(), ledgerFile: nil, cloudAvailable: false, engines: OfflineCloud())
    }
}

@MainActor
final class TestNews: OptIn.Site {
    var response: Result<Void, OptIn.Failure> = .failure(.unreachable)
    private(set) var attempts = 0

    let paths = CurrentValueSubject<Bool, Never>(true)
    var connectivity: AnyPublisher<Bool, Never> { paths.eraseToAnyPublisher() }

    func post(email: String, list: OptIn.List, source: OptIn.Source) -> Future<Result<Void, OptIn.Failure>, Never> {
        attempts += 1
        return Future { [response] in $0(.success(response)) }
    }
}

struct OfflineFilters: FilterDownloads {
    func fetch(_ url: URL) async throws -> Data {
        XCTFail("Unexpected filter download")
        throw URLError(.cancelled)
    }
}

struct OfflineUpdates: UpdateSource {
    var release: Updater.Release? = nil
    var diskImage: URL?

    func latest() async -> Updater.Bulletin? {
        release.map { Updater.Bulletin(release: $0, engine: nil, packages: []) }
    }

    func disk(_ release: Updater.Release) async throws -> URL {
        guard let diskImage else { throw URLError(.notConnectedToInternet) }
        return diskImage
    }

    func install(_ release: Updater.Release) async throws { throw URLError(.notConnectedToInternet) }
}

private struct OfflineDescriptions: SiteDescriptions {
    func template(at description: URL, for host: String) async -> String? { nil }
}

@MainActor
final class TestPageHealth: PageResponsiveness {
    var responsive = true
    private(set) var requests = 0
    func isResponsive(_ page: WKWebView) -> Bool {
        requests += 1
        return responsive
    }
}

extension PageProcesses {
    static func isolated() -> PageProcesses {
        PageProcesses(location: SiteLocation(source: nil), hosts: NativeHosts(), health: TestPageHealth())
    }
}

@MainActor
struct TestDefaultApplications: DefaultApplications {
    var handlesWeb = false
    var handlesMail = false
    var mailName: String? { nil }
    func request(_ scheme: LinkScheme) -> AnyPublisher<Bool, Never> {
        Just(false).eraseToAnyPublisher()
    }
}

struct TestAppleHelper: ApplePasswordHelper {
    var reason = "no keeper runs"
    let build: () throws -> AppleLink
    var canOffer: Bool { false }
    func makeLink(kept: Bool) throws -> AppleLink { try build() }
    func silence() -> String { reason }
}

@MainActor
private final class TestClipboard: ClipboardSource {
    private var own: NSPasteboard?

    var board: NSPasteboard {
        if let own { return own }
        let made = NSPasteboard.withUniqueName()
        own = made
        return made
    }

    func clear() {
        own?.releaseGlobally()
        own = nil
    }
}

extension ProxySessions {
    convenience init() {
        self.init(responses: .isolated(URLCache(memoryCapacity: 1_048_576, diskCapacity: 0, diskPath: nil)))
    }
}

@MainActor
struct TestDesktopActivity: DesktopActivity {
    let isActive = false
    let appEvents = NotificationCenter()
    let workspaceEvents = NotificationCenter()
    var frontmost: NSRunningApplication? { nil }
}

@MainActor
final class TestApplicationRoutes: ApplicationRoutes {
    var browsers: [OtherBrowsers.App] = []
    private(set) var menuLookups = 0

    func installedBrowsers() -> [OtherBrowsers.App] {
        menuLookups += 1
        return browsers
    }

    var installed: [String: URL] = [:]
    var choices: [String: [URL]] = [:]
    var preferred: [String: URL] = [:]
    private(set) var lookups: [URL] = []
    private(set) var opened: [(url: URL, application: URL?)] = []
    private(set) var launched: [String] = []

    func handler(for url: URL) -> URL? {
        lookups.append(url)
        return preferred[url.scheme ?? ""]
    }

    func handlers(for url: URL) -> [URL] {
        lookups.append(url)
        return choices[url.scheme ?? ""] ?? []
    }

    func application(id: String) -> URL? { installed[id] }

    func launch(id: String) { launched.append(id) }

    private(set) var revealed: [URL] = []
    var icons: [URL: NSImage] = [:]

    func reveal(_ file: URL) { revealed.append(file) }
    func icon(for file: URL) -> NSImage { icons[file] ?? NSImage(size: NSSize(width: 16, height: 16)) }
    func icon(for type: UTType) -> NSImage { NSImage(size: NSSize(width: 16, height: 16)) }

    func open(_ url: URL) { opened.append((url, nil)) }

    func open(_ url: URL, with application: URL) { opened.append((url, application)) }
}

private struct TestMediaKeyClock: MediaKeyClock {
    func deadline() -> AnyPublisher<Void, Never> {
        Empty(completeImmediately: false).eraseToAnyPublisher()
    }
}
