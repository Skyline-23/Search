import Foundation

/// Session migration can finish before a service starts. A registry
/// resolves this input only once, on first use.
@MainActor
protocol ApplicationSource {
    var desktop: any DesktopActivity { get }
    var journals: WindowJournals { get }
    var proxy: BrowserProxy { get }
    var spotify: SpotifyPlayer { get }
    var updater: Updater { get }
    var shortcuts: ShortcutStore { get }
    var preferences: Preferences { get }
    var directory: ProfileDirectory { get }
    func makeDependencies(in windows: Browsers) -> AppDependencies
    // File and History menus can ask about iCloud before the first
    // window. They must not start WebKit or allocate a folder device.
    func makeSync(in windows: Browsers) -> SyncServices
}

/// Only the application and window factories see the whole graph. Each
/// feature receives its own inputs when the owner of its state is made.
@MainActor
struct AppDependencies: ApplicationSource {
    let desktop: any DesktopActivity
    let journals: WindowJournals
    let spotify: SpotifyPlayer
    let updater: Updater
    let preferences: Preferences
    var directory: ProfileDirectory
    let automation: AutomationAccess
    var pages: PageDependencies
    var signIn: SignInProviders
    var permissions: WebPermissions
    var tools: WindowTools
    let fileTransfers: TransferServices
    var search: any SearchProviders
    let sync: SyncEnvironment
    let launch: FirstWindow

    var proxy: BrowserProxy { pages.extensionStorage.proxy }
    var shortcuts: ShortcutStore { tools.shortcuts }
    var defaults: UserDefaults { preferences.store }
    func makeDependencies(in windows: Browsers) -> AppDependencies { self }

    func makeSync(in windows: Browsers) -> SyncServices {
        SyncServices(library: SyncLibrary(windows: windows, preferences: preferences, directory: directory),
                     environment: sync)
    }

    func makePages(in windows: Browsers) -> PageServices {
        let services = PageServices(windows: windows, prefs: preferences, directory: directory,
                                    inputs: pages, passkeys: signIn.passkeys,
                                    destinations: BrowserMenuSource(apps: tools.routes, probe: Store.testing ? windows.linkProbe : nil))
        tools.shortcuts.commandSource = services.extensions
        return services
    }
}
