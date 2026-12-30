import AppKit
import Combine
import WebKit

/// The registry retains the source, which constructs one set of adapters
/// for this launch. Keep the catalogue, preferences and sync independently
/// lazy so menu creation cannot start page or download services.
@MainActor
final class LiveApplication: ApplicationSource {
    private lazy var applications = WorkspaceApplications()
    var desktop: any DesktopActivity { applications }

    private var importLocations: ImportLocations {
        if Store.testing {
            return ImportLocations(fixtures: folder.appendingPathComponent("Import", isDirectory: true))
        }
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        return ImportLocations(support: files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
                               safari: home.appendingPathComponent("Library/Safari", isDirectory: true),
                               applications: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")])
    }

    private lazy var sleepingPictures: SleepingPictures = {
        let name = "com.officecommun.search.sleeping" + (Store.world.map { "." + $0 } ?? "")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        return SleepingPictures(root: root)
    }()

    private let settings: UserDefaults
    private let folder: URL
    private let writer: FileWriter
    private let backups: Backups
    private(set) lazy var journals = WindowJournals(backups: backups, writer: writer)
    private let deletion = AppProfileDeletion()
    private let sync: SyncEnvironment
    private weak var registry: Browsers?
    private var captured: AnyCancellable?
    private var trim: Trim?
    private var locationNotice: AnyCancellable?
    private var updateNotices: AnyCancellable?
    private let clipboard = MacClipboard(probe: Store.testing ? ProcessInfo.processInfo.environment["SEARCH_CLIPBOARD"] : nil)
    private lazy var packages = DevToolsPackages(
        settings: settings, sessions: proxy.sessions, clipboard: clipboard, folder: folder,
        suiteBase: Store.testing ? "com.officecommun.search.test.\(Store.world ?? "test")"
            : (Bundle.main.bundleIdentifier ?? "com.officecommun.search"),
        temporary: FileManager.default.temporaryDirectory)
    private lazy var assistance = PageAssistance(settings: settings, folder: folder, sessions: proxy.sessions,
                                                 temporaryKeys: Store.testing)
    private var addOns: AnyCancellable?
    private(set) lazy var spotify = SpotifyPlayer(
        source: Store.testing ? .quiet : .application(SpotifyBridge()),
        sessions: Store.testing ? nil : proxy.sessions, applications: applications)
    private(set) lazy var updater: Updater = {
        let updater = Updater(settings: settings, source: SignedUpdates(sessions: proxy.sessions),
                              opener: Store.testing ? nil : applications)
        addOns = updater.bulletins.sink { [weak self] bulletin in
            if let offer = bulletin.engine {
                self?.assistance.engine.offered = offer
                self?.assistance.engine.refreshState()
            }
            self?.packages.offered = bulletin.packages
        }
        return updater
    }()
    private let benchApproval = SwitchMark(service: "com.officecommun.search.bench")
    private lazy var agentAccess: AgentAccess = {
        let account = Store.world.map { "trusted (\($0))" } ?? "trusted"
        let vault = KeychainVault(service: "com.officecommun.search.agents.trusted", account: account)
        return AgentAccess(folder: folder.appendingPathComponent("Agent"), vault: vault)
    }()
    private(set) lazy var shortcuts = ShortcutStore(settings: settings)
    // Read the launch-only extension setting before constructing WebKit.
    // Reading Preferences here would in turn require the profile directory.
    private(set) lazy var proxy: BrowserProxy = {
        let separate: Bool
        if #available(macOS 15.4, *) { separate = settings.bool(forKey: "profiles.extensions") }
        else { separate = false }
        return BrowserProxy(defaults: settings, passwords: ProxySecret(), sessions: ProxySessions(responses: .application),
                            separateProfiles: separate)
    }()
    private(set) lazy var directory = ProfileDirectory.production(settings: settings, backups: backups, writer: writer,
                                                                 deletion: deletion, proxy: proxy)
    private lazy var network = WebsiteNetwork(stores: directory.websites)
    private lazy var scrollbars = Scrollbars()
    private(set) lazy var preferences: Preferences = {
        let preferences = Preferences(
            store: settings, environment: .application(folder: folder, directory: directory,
                                                        motion: applications, agents: agentAccess,
                                                        bench: benchApproval, windows: registry))
        scrollbars.follow(preferences.$scrollbarsFade)
        network.follow(preferences.$keepsSignIns.eraseToAnyPublisher())
        return preferences
    }()

    init(storage: LaunchStorage) {
        settings = storage.settings
        folder = storage.folder
        let backups = Backups(root: folder)
        self.backups = backups
        writer = FileWriter(backups: backups)
        sync = .application(backups: backups)
    }

    func makeWindows() -> Browsers {
        precondition(registry == nil)
        let rows = DiskSessionRows(backups: backups, writer: writer)
        let files = DiskPinFiles(folder: folder, writer: writer, sessions: rows, spaces: directory.spaceFiles)
        let pins = PinLibrary(files: files)
        let records = DiskWindowRecords(file: folder.appendingPathComponent("windows.json"), writer: writer)
        let performance = PerfLog(enabled: Store.testing && ProcessInfo.processInfo.environment["SEARCH_PERF"] != nil)
        let windows = Browsers(pins: pins, feeds: FeedSession(), records: records, sessions: rows,
                               performance: performance, draws: ViewDraws(enabled: Store.testing),
                               input: .application, application: self)
        registry = windows
        deletion.windows = windows
        return windows
    }

    func makeSync(in windows: Browsers) -> SyncServices {
        SyncServices(library: SyncLibrary(windows: windows, preferences: preferences, directory: directory),
                     environment: sync)
    }

    func makeDependencies(in windows: Browsers) -> AppDependencies {
        precondition(registry === windows)
        let notifications = SiteNotifications(preferences: preferences, windows: windows,
                                              deliver: !Store.testing)
        let sessions = WebsiteSessions(settings: settings, directory: directory, folder: folder,
                                       responses: proxy.sessions.responses, policy: network, observeInput: true,
                                       restorations: network.restorations)
        let location = SiteLocation(source: Store.testing ? nil : SystemLocationSource())
        locationNotice = location.refused.sink { [weak windows] in
            windows?.front?.announce("macOS isn't sharing your location with Search")
        }
        let processes = PageProcesses(location: location, hosts: NativeHosts(), health: WebKitResponsiveness())
        trim = Trim(
            background: desktop.appEvents.publisher(for: NSApplication.didResignActiveNotification)
                .map { _ in () }.eraseToAnyPublisher(),
            rulesBuilt: processes.rulesBuilt.eraseToAnyPublisher(), heap: MacHeap())
        let fetches = Fetches(lists: DownloadDirectory(folder: folder, writer: writer), picker: DownloadPicker(),
                              processes: processes, network: network)
        let screenshots = Screenshots(destination: Store.testing ? .probe(in: settings) : .system)
        captured = screenshots.added.sink { [weak windows, lists = fetches.lists] capture in
            lists.list(for: windows?.front?.profileID ?? Profile.personalID).add(capture)
        }
        // A missing probe address must never fall back to the real list.
        let news = ApplicationNews(
            base: Store.testing ? ProcessInfo.processInfo.environment["SEARCH_OPTIN_URL"].flatMap(URL.init(string:)) : OptIn.base,
            connectivity: Store.testing ? Just(true).eraseToAnyPublisher()
                : NetworkPathState.system().map(\.connected).eraseToAnyPublisher())
        let dev = DevMode(preferences: preferences)
        let dusk = Dusk(settings: preferences.store, enabled: preferences.$darkensPages.eraseToAnyPublisher())
        let blocking = PageBlocking(store: WKContentRuleListStore.default(), settings: preferences.store,
                                    cache: folder.appendingPathComponent("Shield Filters"),
                                    downloads: SubscriptionDownloads(sessions: proxy.sessions),
                                    sites: .init(fixtures: Store.testing ? settings : nil))
        let icons = Favicons(folder: folder.appendingPathComponent("icons", isDirectory: true),
                             network: ProfileIconNetwork(proxy: proxy))
        let pages = PageDependencies(
            input: PageInput(physical: !Store.testing, motion: preferences.motion), processes: processes,
            pictures: sleepingPictures,
            retries: PageRetries(paths: Store.testing ? Empty().eraseToAnyPublisher() : NetworkPathState.system(),
                                 probe: Store.testing ? .init() : nil),
            learnedSites: LearnedSites(file: folder.appendingPathComponent("search-sites.json"), writer: writer,
                                       descriptions: PersonalSiteDescriptions(proxy: proxy)),
            clipboard: clipboard,
            connections: LivePageConnections(network: network, routing: proxy, sites: notifications, servers: LocalServers(mode: dev)),
            extensionStorage: InstalledExtensions(folder: folder, settings: preferences.store, proxy: proxy),
            extensionDevices: MacExtensionDevices(clipboard: clipboard),
            memory: PageMemoryInput(
                ticks: Timer.publish(every: 60, tolerance: 15, on: .main, in: .common)
                    .autoconnect().map { _ in () }.eraseToAnyPublisher(),
                meter: ProcessFootprints()),
            sessions: sessions,
            loading: PageLoading(signIns: sessions.sharing, scripts: PageScriptCache(), blocking: blocking,
                                 dev: dev, packages: packages),
            display: PageDisplay(appearance: dusk,
                                 styles: SiteStyles(file: folder.appendingPathComponent("styles.json"),
                                                    fonts: SiteFonts(catalog: InstalledFonts())),
                                 scripts: UserScripts(folder: folder.appendingPathComponent("Scripts", isDirectory: true)),
                                 icons: icons, articles: ArticleRenderer(),
                                 titleModel: OnDeviceTitles(), titleDelay: .seconds(1), power: SystemPagePower(),
                                 mediaActivity: ProcessActivity(source: MacActivity(
                                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Picture in Picture")),
                                 contrast: applications.contrastChanges()),
            panels: SidePanelPages(preferences: preferences),
            observeCapture: true,
            translation: Store.testing && ProcessInfo.processInfo.environment["SEARCH_TRANSLATE_FAKE"] != nil
                ? .markers : .system,
            handlers: PageHandlers(drafts: PageDrafts(), ambient: YouTubeAmbient(hosts: blocking.shield.sites.youtubeHosts),
                                   mediaKeys: .application(preferences, center: desktop.appEvents),
                                   dialogs: PageDialogs(probe: Store.testing ? .init() : nil),
                                   paymentFrames: Store.testing ? TestPaymentFrames() : nil)
        )
        let locks = ScreenLock.events(workspace: desktop.workspaceEvents,
                                      distributed: DistributedNotificationCenter.default())
        let owner: any DeviceOwner = Store.testing ? ProbeOwner() : SystemOwner()
        let protection = PasswordProtection(settings: settings, owner: owner, locks: locks)
        let cards = CardKeeper(shelf: Store.testing ? MemoryShelf() : KeychainShelf(),
                               proof: CardProof(owner: owner, locks: locks), settings: settings)
        let passwords = KeychainPasswords(protection: protection)
        let permission = PasskeyPermission(source: !Store.testing && preferences.passkeysPossible ? MacPasskeyPermission() : nil)
        let keeper = AppleKeeperFiles(root: folder)
        let pairings: any PairingStore = Store.testing ? ProbePairings(files: keeper) : KeychainPairings()
        let signIn = SignInProviders(
            protection: protection, cards: cards, passwords: passwords, library: passwords, importer: PasswordImport(),
            apple: ApplicationAppleConnections(preferences: preferences, pairings: pairings, hosts: processes.hosts,
                                               socket: keeper.socket,
                                               events: AppleConnectionEvent.events(for: desktop),
                                               probe: Store.testing ? ProbeAppleConnections() : nil),
            passkeys: Passkeys(offers: preferences.$passkeys.eraseToAnyPublisher(), permission: permission,
                               securityKeys: Store.testing || preferences.passkeysPossible)
        )
        return AppDependencies(
            desktop: desktop,
            journals: journals,
            spotify: spotify, updater: updater, preferences: preferences, directory: directory,
            automation: AutomationAccess(agents: agentAccess,
                                         bench: BenchAccess(socket: folder.appendingPathComponent("bench.sock"),
                                                            approval: benchApproval,
                                                            activity: ProcessActivity(source: MacActivity(
                                                                options: .userInitiated, reason: "Bench")))),
            pages: pages, signIn: signIn,
            permissions: WebPermissions(choices: CaptureChoices(settings: preferences.store),
                                        trust: TrustAnswers(), certificates: ClientCertificates(source: KeychainCertificates()),
                                        siteCertificates: MacSiteCertificates(), portal: CaptivePortal(),
                                        notifications: notifications),
            tools: WindowTools(curtain: Curtain(file: folder.appendingPathComponent("hidden.json")),
                               floater: Float(settings: settings, motion: preferences.motion,
                flicks: preferences.$floatFlicks, minimizes: preferences.$floatMinimizes), fetches: fetches,
                               assistance: assistance, screenshots: screenshots,
                               captures: PageCaptures(clipboard: clipboard, probeFolder: Store.testing ? folder : nil),
                               menuProbe: Store.testing ? MenuProbe() : nil,
                               shortcuts: shortcuts, launcherKey: HotKey(),
                               defaults: applications, routes: applications,
                               sharing: SystemLinkSharing(),
                               contacts: SystemContacts(preferences: preferences), news: news,
                               meetings: MeetingClock(reader: MeetingReader(), center: desktop.appEvents,
                                                      workspace: desktop.workspaceEvents,
                                                      preferences: preferences)),
            fileTransfers: TransferServices(store: preferences.store, locations: importLocations,
                                            imports: FileImports(reader: ImportFileReader(), archives: SearchArchiveReader()),
                                            exports: FileExports()),
            search: ApplicationSearch(devices: windows.synchronization),
            sync: sync,
            launch: FirstWindow.production(self)
        )
    }

    fileprivate func startServices(_ window: Browser) {
        let prefs = window.prefs
        window.directory.seedHistories(settings: window.defaults)
        window.pageServices.loading.shield.enabled = prefs.shielded
        window.pageServices.loading.shield.compile()
        window.webPermissions.portal.follow(prefs.$detectsCaptivePortals.eraseToAnyPublisher())
        window.pageServices.loading.filters.start()
        if #available(macOS 15.4, *) { window.extensionOwner.start(for: window) }
        if prefs.bench {
            window.automation.bench.start(for: window)
        } else if prefs.benchRefused {
            window.announce("“Let a script drive Search” was turned on outside Settings, and stays off")
        }
        if prefs.agents {
            window.automation.agents.start()
        } else if prefs.agentsRefused {
            window.announce("“Let coding agents use Search” was turned on outside Settings, and stays off")
        }
        window.welcoming = !prefs.welcomed
        window.newsShowing = WhatsNew.due(prefs: prefs, welcoming: window.welcoming, store: prefs.store)
        updateNotices = updater.messages.sink { [weak window] line in window?.announce(line) }
        updater.start()
        // With your other Macs, if that is on (see Sync.swift).
        window.windows.synchronization.folder.start()
        // With iCloud, if that is on instead (see ICloudSync.swift).
        window.windows.synchronization.cloud.start()
        // An icon that arrives is looked for again by every tab showing
        // that site, in every window, not only the one that asked for it:
        // each puts on its own page's, or its nearest neighbour's.
        window.windows.observeIconSites(window.pageServices.display.icons.changedSites)
        // What a deleted space left behind, if WebKit wouldn't let it go then.
        window.directory.websites.sweep()
    }
}

/// The oldest window starts the process services. Mark it started first
/// since launching a service can itself cause another window to open.
@MainActor
final class FirstWindow {
    private let openings = PassthroughSubject<Browser, Never>()
    private var services: AnyCancellable?
    private var started = false

    var first: AnyPublisher<Browser, Never> { openings.eraseToAnyPublisher() }

    static func production(_ owner: LiveApplication) -> FirstWindow {
        let opening = FirstWindow()
        opening.services = opening.first.sink { [weak owner] in owner?.startServices($0) }
        return opening
    }

    func open(_ window: Browser) {
        guard !started else { return }
        started = true
        openings.send(window)
        openings.send(completion: .finished)
        services = nil
    }
}

private extension MediaKeysKeeper {
    static func application(_ preferences: Preferences, center: NotificationCenter) -> MediaKeysKeeper {
        let front = center.publisher(for: NSApplication.didBecomeActiveNotification).map { _ in true }
        let back = center.publisher(for: NSApplication.didResignActiveNotification).map { _ in false }
        let activity = front.merge(with: back).prepend(NSApp?.isActive ?? false)
        return MediaKeysKeeper(activity: activity.eraseToAnyPublisher(),
                               preference: preferences.$keepsMediaKeys.eraseToAnyPublisher())
    }
}

/// Do not start reading the cloud ledger when an empty window is created.
private struct ApplicationSearch: SearchProviders {
    let devices: any DeviceSuggestions
    func offers(for typed: String) -> [Suggestion] { devices.offers(for: typed) }
}

@MainActor
private final class ApplicationNews: OptIn.Site {
    let connectivity: AnyPublisher<Bool, Never>
    private let base: URL?
    private var session: URLSession?

    init(base: URL?, connectivity: AnyPublisher<Bool, Never>) {
        self.base = base
        self.connectivity = connectivity
    }

    deinit { session?.finishTasksAndInvalidate() }

    func post(email: String, list: OptIn.List, source: OptIn.Source) -> Future<Result<Void, OptIn.Failure>, Never> {
        guard let base else { return Future { $0(.success(.failure(.unreachable))) } }
        let session = session ?? URLSession(configuration: OptIn.configuration())
        self.session = session
        return OptIn.send(email: email, list: list, source: source, base: base, session: session)
    }
}

@MainActor
private final class ApplicationAppleConnections: AppleConnections {
    private let preferences: Preferences
    private let pairings: any PairingStore
    private let hosts: NativeHosts
    private let probe: ProbeAppleConnections?
    private let events: AnyPublisher<AppleConnectionEvent, Never>

    private let socket: URL
    var keeperSocket: URL? { socket }

    init(preferences: Preferences, pairings: any PairingStore, hosts: NativeHosts, socket: URL,
         events: AnyPublisher<AppleConnectionEvent, Never>, probe: ProbeAppleConnections?) {
        self.events = events
        self.socket = socket
        self.hosts = hosts
        self.preferences = preferences
        self.pairings = pairings
        self.probe = probe
    }

    // A debug process may resume its own made-up pairing across launches.
    // The helper for an individual window must never perform that recovery.
    private lazy var helper: any ApplePasswordHelper = probe == nil
        ? InstalledPasswordHelper(hosts: hosts, socket: socket) : StandInLink(socket: socket)
    private(set) lazy var keeper = ApplePasswords(
        helper: helper, policy: preferences, pairings: pairings, recovery: KeeperRecovery(socket: socket),
        entitled: ApplePasswords.holdsBrowserEntitlement, events: events
    )

    func forWindow() -> ApplePasswords { probe?.forWindow() ?? keeper }
}

private struct SubscriptionDownloads: FilterDownloads {
    let sessions: ProxySessions
    func fetch(_ url: URL) async throws -> Data { try await CustomFilters.download(url, sessions: sessions) }
}

private extension SpotifySource {
    static func application(_ bridge: SpotifyBridge) -> SpotifySource {
        SpotifySource(
            running: { SpotifyBridge.running?.processIdentifier },
            permission: { pid, ask in await bridge.permission(pid: pid, ask: ask) },
            query: { await bridge.query() },
            send: { command in
                guard SpotifyBridge.running != nil else { return }
                bridge.send(command)
            },
            activate: { SpotifyBridge.running?.activate(options: []) },
            timeline: { await bridge.timeline() },
            seek: { bridge.seek($0) }
        )
    }
}
