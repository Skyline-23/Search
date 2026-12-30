import Combine
import NativeMessaging
import SitePermissions
import WebKit

@MainActor
protocol PageResponsiveness {
    func isResponsive(_ page: WKWebView) -> Bool
}

/// A missing or unreadable signal cannot justify ending a process.
struct WebKitResponsiveness: PageResponsiveness {
    func isResponsive(_ page: WKWebView) -> Bool {
        let key = "_webProcessIsResponsive"
        guard page.responds(to: NSSelectorFromString(key)) else { return true }
        return page.value(forKey: key) as? Bool ?? true
    }
}

@MainActor
final class PageProcesses {
    let health: any PageResponsiveness
    private let location: SiteLocation

    let hosts: NativeHosts
    let rulesBuilt = PassthroughSubject<Void, Never>()

    init(location: SiteLocation, hosts: NativeHosts, health: any PageResponsiveness) {
        self.health = health
        self.location = location
        self.hosts = hosts
    }

    /// Ends `web`'s page process if WebKit says it has stopped answering
    /// (its own responsiveness timer, the one behind Safari's "This webpage
    /// is not responding"). True if it was ended. Pages of the same site
    /// sharing that process were stuck with it, and come back as theirs is
    /// next shown (Browser.pageProcessEnded).
    func endIfHung(_ web: WKWebView) -> Bool {
        let end = NSSelectorFromString("_killWebContentProcessAndResetState")
        guard web.responds(to: end), !Web.closed(web), !health.isResponsive(web) else { return false }
        // Not _killWebContentProcess, which on macOS 27 leaves the process
        // running.
        web.perform(end)
        return true
    }

    /// One pool for every tab. The property is deprecated and said to do
    /// nothing now, but a configuration without it gets a pool of its own
    /// when its view is made — so every new tab started a web process from
    /// cold, fonts registered and all, on the main thread, before its page
    /// could begin: 41 to 59 ms from a bookmark or Return to the load
    /// starting, the window stuck meanwhile. Sharing one lets WebKit have
    /// the next process ready: 9 to 10 ms, for the same memory and the same
    /// number of processes (measured with ./bench bookmark URL new, 24 Sep 2026).
    /// It also carries Search's geolocation provider (see SiteLocation),
    /// which asks macOS nothing until a page you allowed wants a position.
    private(set) lazy var pool: WKProcessPool = {
        let pool = WKProcessPool()
        location.provide(pool)
        return pool
    }()

    func configure(_ configuration: WKWebViewConfiguration) {
        configuration.processPool = pool
    }

    /// Register only after a site has been allowed to use local servers.
    private(set) lazy var localServers: Bool = {
        let secure = NSSelectorFromString("_registerURLSchemeAsSecure:")
        guard pool.responds(to: secure) else { return false }
        _ = pool.perform(secure, with: LocalServers.scheme)
        return true
    }()
}
