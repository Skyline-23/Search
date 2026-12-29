import Combine
import WebKit

extension AgentAccess {
    static let live = AgentAccess(folder: Store.file("Agent"), vault: KeychainVault.agents)
}

/// Session migration needs a window journal before any process services
/// are started. The composition root resolves the graph on first use.
@MainActor
protocol ApplicationSource {
    func makeDependencies() -> AppDependencies
}

struct LiveApplication: ApplicationSource {
    func makeDependencies() -> AppDependencies { .live }
}

/// Production wiring lives here. Construct the long-lived connections once,
/// resolve a profile for each window and create fresh window state for it.
/// A test can construct a separate graph without resetting the running app.
@MainActor
struct AppDependencies: ApplicationSource {
    func makeDependencies() -> AppDependencies { self }

    var preferences: Preferences
    var defaults: UserDefaults { preferences.store }
    let curtain: Curtain
    let floater: Float
    var fetches: Fetches
    var agentAccess: AgentAccess
    let connections: any PageConnections
    var loading: PageLoading
    var display: PageDisplay
    var permissions: WebPermissions
    let tools: WindowTools
    let capture: WebCaptureEvents
    let handlers: PageHandlers
    let passkeys: any PasskeyHandling
    var fileTransfers: TransferServices
    var signIn: () -> SignInServices
    var search: SearchProviders
    var directory: ProfileDirectory
    var launch: FirstWindow

    func pages(in windows: Browsers) -> PageServices {
        PageServices(windows: windows, prefs: preferences, directory: directory, display: display, loading: loading,
                     connections: connections, passkeys: passkeys, capture: capture, handlers: handlers)
    }

    static let live = AppDependencies(
        preferences: Shared.prefs,
        curtain: Shared.curtain, floater: Shared.floater, fetches: Shared.fetches,
        agentAccess: .live,
        connections: LivePageConnections(),
        loading: PageLoading(signIns: SharedSignIns.shared, shield: .shared, dev: { .shared }),
        display: PageDisplay(appearance: .shared, styles: .shared, scripts: .shared,
                             icons: .shared, articles: ArticleRenderer()),
        permissions: WebPermissions(trust: TrustAnswers(), certificates: ClientCertificates(source: KeychainCertificates()),
                                    portal: .shared, notifications: { .shared }),
        tools: WindowTools(panels: { .shared }, shortcuts: { .shared }, contacts: { MeCard.shared }),
        capture: .observingExtensions(),
        handlers: PageHandlers(drafts: .shared, ambient: .shared, mediaKeys: { .shared }),
        passkeys: Passkeys.shared,
        fileTransfers: TransferServices(store: Shared.prefs.store, imports: FileImports(), exports: FileExports()),
        signIn: productionSignIn,
        search: SearchProviders(address: { AddressWorker() }, find: { PageFind() },
                                otherDevices: { ICloudSync.shared.offers(for: $0) }),
        directory: Shared.directory,
        launch: FirstWindow.production()
    )

    private static let passwordImports = PasswordImport()

    private static func productionSignIn() -> SignInServices {
        SignInServices(
            passwords: KeychainPasswords(), library: KeychainPasswords(), importer: passwordImports,
            apple: Store.testing ? StandInLink.connection() : .shared, passkeys: Passkeys.shared
        )
    }

    /// The oldest window starts the process services. Mark it started first
    /// since launching a service can itself cause another window to open.
    @MainActor
    final class FirstWindow {
        private let openings = PassthroughSubject<Browser, Never>()
        private var services: AnyCancellable?
        private var started = false

        var first: AnyPublisher<Browser, Never> { openings.eraseToAnyPublisher() }

        fileprivate static func production() -> FirstWindow {
            let opening = FirstWindow()
            opening.services = opening.first.sink { AppDependencies.startServices($0) }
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

    private static func startServices(_ window: Browser) {
        let prefs = window.prefs
        window.directory.seedHistories(settings: window.defaults)
        window.pageServices.loading.shield.enabled = prefs.shielded
        window.pageServices.loading.shield.compile()
        window.webPermissions.portal.setEnabled(prefs.detectsCaptivePortals)
        CustomFilters.shared.start()
        if #available(macOS 15.4, *) { Extensions.of(window.profileID).start(for: window) }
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
        window.newsShowing = WhatsNew.due(prefs: prefs, welcoming: window.welcoming)
        // Once a day, quietly: is there a newer one?
        Updater.shared.checkIfDue { [weak window] line in window?.announce(line) }
        // With your other Macs, if that is on (see Sync.swift).
        Sync.shared.start()
        // With iCloud, if that is on instead (see ICloudSync.swift).
        ICloudSync.shared.start()
        // An icon that arrives is looked for again by every tab showing
        // that site, in every window, not only the one that asked for it:
        // each puts on its own page's, or its nearest neighbour's.
        window.windows.observeIconSites(window.pageServices.display.icons.changedSites)
        // What a deleted space left behind, if WebKit wouldn't let it go then.
        Spaces.sweep()
    }
}
