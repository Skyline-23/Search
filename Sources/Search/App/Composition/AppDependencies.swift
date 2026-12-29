import Combine
import WebKit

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
    var web: WebServices
    let automation: AutomationServices
    var importRecords: ImportRecords
    var historyImport: HistoryImport
    var imports: FileImports
    var exports: FileExports
    var signIn: () -> SignInServices
    var makeAddressWorker: () -> any AddressSearching
    var makePageFind: () -> any PageFinding
    var directory: ProfileDirectory
    var profile: (ProfileDirectory, UUID) -> ProfileDependencies
    let otherDevices: (String) -> [Suggestion]
    var launch: FirstWindow

    static let live = AppDependencies(
        preferences: Shared.prefs,
        curtain: Shared.curtain, floater: Shared.floater, fetches: Shared.fetches,
        web: WebServices(shield: .shared, portal: .shared, icons: .shared, appearance: .shared,
                         styles: .shared, scripts: .shared, panels: { .shared }, notifications: { .shared },
                         dev: { .shared }, mediaKeys: { .shared }, drafts: .shared, ambient: .shared,
                         proxy: { .shared }, servers: { .shared }, watchScreen: { web in
                             if #available(macOS 15.4, *) { ExtensionCapture.shared.watchScreen(web) }
                         },
                         contacts: { .shared }, shortcuts: { .shared }, watchCapture: { web, frame in
                             if #available(macOS 15.4, *) { ExtensionCapture.shared.watchCapture(web, frame: frame) }
                         }),
        automation: AutomationServices(bench: { .shared }, agents: { .shared }),
        importRecords: ImportRecords(store: Shared.prefs.store),
        historyImport: HistoryImport(worker: HistoryMergeWorker()),
        imports: FileImports(), exports: FileExports(),
        signIn: productionSignIn, makeAddressWorker: { AddressWorker() }, makePageFind: { PageFind() },
        directory: Shared.directory, profile: { $0.dependencies(for: $1) },
        otherDevices: { ICloudSync.shared.offers(for: $0) },
        launch: FirstWindow.production()
    )

    /// A view can exist before it joins a window. Its relay must work
    /// then as well, using the same coordinator as regular windows.
    static let pagePasskeys = Passkeys.shared
    private static let passwordImports = PasswordImport()

    private static func productionSignIn() -> SignInServices {
        SignInServices(
            passwords: .init(accounts: Vault.kept(matching:wide:), ask: Vault.FillProof.ask,
                             login: Vault.login, touch: Vault.touch),
            library: KeychainPasswords(), importer: passwordImports,
            apple: Store.testing ? StandInLink.connection() : .shared, passkeys: pagePasskeys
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
        window.webServices.shield.enabled = prefs.shielded
        window.webServices.shield.compile()
        window.webServices.portal.setEnabled(prefs.detectsCaptivePortals)
        CustomFilters.shared.start()
        if #available(macOS 15.4, *) { Extensions.of(window.profileID).start(for: window) }
        if prefs.bench {
            window.automation.bench().start(for: window)
        } else if prefs.benchRefused {
            window.announce("“Let a script drive Search” was turned on outside Settings, and stays off")
        }
        if prefs.agents {
            window.automation.agents().start()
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
        window.windows.observeIconSites(window.webServices.icons.changedSites)
        // What a deleted space left behind, if WebKit wouldn't let it go then.
        Spaces.sweep()
    }
}
