import Foundation

/// Session migration can finish before a service starts. A registry
/// resolves this input only once, on first use.
@MainActor
protocol ApplicationSource {
    func makeDependencies() -> AppDependencies
}

/// Only the application and window factories see the whole graph. Each
/// feature receives its own inputs when the owner of its state is made.
@MainActor
struct AppDependencies: ApplicationSource {
    let preferences: Preferences
    var directory: ProfileDirectory
    var agentAccess: AgentAccess
    var pages: PageDependencies
    var signIn: SignInProviders
    var permissions: WebPermissions
    var tools: WindowTools
    let fileTransfers: TransferServices
    var search: any SearchProviders
    let launch: FirstWindow

    var defaults: UserDefaults { preferences.store }
    func makeDependencies() -> AppDependencies { self }

    func makePages(in windows: Browsers) -> PageServices {
        let services = PageServices(windows: windows, prefs: preferences, directory: directory,
                                    inputs: pages, passkeys: signIn.passkeys)
        tools.shortcuts.commandSource = services.extensions
        return services
    }
}
