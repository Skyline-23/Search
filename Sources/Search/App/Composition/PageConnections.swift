import WebKit

/// Resolve the profile before handing a store to a platform adapter.
/// A private store uses its profile's proxy and cannot receive notifications.
@MainActor
protocol PageConnections {
    func proxy(_ store: WKWebsiteDataStore, profile: UUID)
    func notifications(_ store: WKWebsiteDataStore)
    func notifications(_ page: WKWebView)
    var servers: any WKURLSchemeHandler { get }
}

struct LivePageConnections: PageConnections {
    let sites: SiteNotifications

    func proxy(_ store: WKWebsiteDataStore, profile: UUID) {
        BrowserProxy.shared.attach(store, profile: profile, private: true)
    }

    func notifications(_ store: WKWebsiteDataStore) {
        sites.attach(store)
    }

    func notifications(_ page: WKWebView) { PageNotifications.provide(page, for: sites) }

    var servers: any WKURLSchemeHandler { LocalServers.shared }
}
