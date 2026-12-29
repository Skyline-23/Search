import Combine
import WebKit

@MainActor
final class PageProcesses {
    private let location: SiteLocation

    let hosts: NativeHosts
    let rulesBuilt = PassthroughSubject<Void, Never>()

    init(location: SiteLocation, hosts: NativeHosts) {
        self.location = location
        self.hosts = hosts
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
