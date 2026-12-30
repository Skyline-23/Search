import Combine
import WebKit

/// Resolve the profile before handing a store to a platform adapter.
/// A private store uses its profile's proxy and cannot receive notifications.
@MainActor
protocol StoreConnections {
    func proxy(_ store: WKWebsiteDataStore, profile: UUID)
    func notifications(_ store: WKWebsiteDataStore)
    var servers: any WKURLSchemeHandler { get }
}

@MainActor
protocol PageConnections: PageInteraction, StoreConnections {
    func prepareOnFirstInput()
    func notifications(_ page: WKWebView)
}

struct LivePageConnections: PageConnections {
    let network: WebsiteNetwork
    let routing: BrowserProxy
    let sites: SiteNotifications
    let servers: any WKURLSchemeHandler

    func prepareNetwork() { network.prepareNetwork() }
    func prepareOnFirstInput() { network.prepareOnFirstInput() }
    func interacted(with page: WKWebView) {
        guard !network.keepsSignIns, let url = page.url else { return }
        _ = WebKitInteraction.record(url, in: page.configuration.websiteDataStore)
    }

    func proxy(_ store: WKWebsiteDataStore, profile: UUID) {
        routing.attach(store, profile: profile, private: true)
    }

    func notifications(_ store: WKWebsiteDataStore) {
        sites.attach(store)
    }

    func notifications(_ page: WKWebView) { sites.pages.provide(page) }
}

@MainActor
enum WebKitInteraction {
    /// Something done to a page through Search's own controls on its behalf
    /// — the floating video's play, pause and skip, the player at the foot
    /// of the sidebar, ⇧⌘M — counted as using the site, as a click on the
    /// page is. Tracking prevention (above) wipes a site it counts as a
    /// tracker once nobody has used it for 30 days, and youtube.com, framed
    /// on every other site, is one: someone who only ever watched, pausing
    /// from the floating video, was signed out every few weeks. A script
    /// run in the page never counts, even with the gesture WebKit lends it
    /// (measured), so it is told so through a name outside the public
    /// framework, the one Safari's own testing uses. Only for a site's own
    /// http(s) page, and only while tracking prevention is on.
    static func record(_ url: URL, in store: WKWebsiteDataStore) -> Future<Void, Never> {
        Future { reply in
            let log = NSSelectorFromString("_logUserInteraction:completionHandler:")
            guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil,
                  store.responds(to: log) else { return reply(.success(())) }
            typealias Log = @convention(c) (AnyObject, Selector, NSURL, @escaping @convention(block) () -> Void) -> Void
            unsafeBitCast(store.method(for: log), to: Log.self)(store, log, url as NSURL) { reply(.success(())) }
        }
    }
}
