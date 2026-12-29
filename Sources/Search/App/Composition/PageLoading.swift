import Combine
import WebKit

/// The first navigation needs both shared sign-ins and the shield.
/// Subsequent loads already have a view and take the gates in sequence.
@MainActor
struct PageLoading {
    var signIns: any PageLoadPrerequisite
    let scripts: PageScriptCache
    let blocking: PageBlocking
    var shield: Shield { blocking.shield }
    var filters: CustomFilters { blocking.filters }
    let dev: DevMode
    let packages: DevToolsPackages

    func ready(in store: WKWebsiteDataStore) -> AnyPublisher<Void, Never> {
        signIns.beforeLoad(in: store)
            .zip(shield.readyForLoad).map { _ in () }.eraseToAnyPublisher()
    }
}

@MainActor
protocol FilterDownloads {
    func fetch(_ url: URL) async throws -> Data
}

/// Both types of rule list use the same WebKit store and site pauses.
/// Preparing a page alone must not start or restore subscriptions.
@MainActor
final class PageBlocking {
    let shield: Shield
    private let store: WKContentRuleListStore?
    private let settings: UserDefaults
    private let cache: URL
    private let downloads: any FilterDownloads
    private(set) lazy var filters = CustomFilters(settings: settings, cache: cache, store: store,
                                                  shield: shield, downloads: downloads)

    init(store: WKContentRuleListStore?, settings: UserDefaults, cache: URL, downloads: any FilterDownloads,
         sites: FilteringSites) {
        self.store = store
        self.settings = settings
        self.cache = cache
        self.downloads = downloads
        shield = Shield(store: store, settings: settings, sites: sites)
    }
}
