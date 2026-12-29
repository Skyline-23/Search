import WebKit

/// Resolve the profile before handing a store to a platform adapter.
/// A private store uses its profile's proxy and cannot receive notifications.
@MainActor
protocol PageConnections {
    func proxy(_ store: WKWebsiteDataStore, profile: UUID)
    func notifications(_ store: WKWebsiteDataStore)
    func extensions(_ config: WKWebViewConfiguration, profile: UUID, shy: Bool)
    var servers: any WKURLSchemeHandler { get }
}

struct LivePageConnections: PageConnections {
    func proxy(_ store: WKWebsiteDataStore, profile: UUID) {
        BrowserProxy.shared.attach(store, profile: profile, private: true)
    }

    func notifications(_ store: WKWebsiteDataStore) {
        SiteNotifications.shared.attach(store)
    }

    func extensions(_ config: WKWebViewConfiguration, profile: UUID, shy: Bool) {
        if #available(macOS 15.4, *) {
            let owner = Extensions.of(profile)
            if !shy || owner.contexts.values.contains(where: \.hasAccessToPrivateData) { owner.attach(config) }
        }
    }

    var servers: any WKURLSchemeHandler { LocalServers.shared }
}
