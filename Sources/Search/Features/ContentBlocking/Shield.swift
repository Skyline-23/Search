import Combine
import ContentRules
import CryptoKit
import WebKit

/// Document scripts, WebKit rules and the native message handler must
/// agree on the exact sites. Only a test launch supplies local stand-ins.
struct FilteringSites: Sendable {
    let youtubeHosts: [String]
    let rules: BuiltInRules
    let adWalls: [String]

    init(fixtures: UserDefaults? = nil) {
        let local = fixtures?.stringArray(forKey: "test.youtubeHosts") ?? []
        youtubeHosts = YouTubeAds.hosts + local
        rules = BuiltInRules(youtubeHosts: local,
                             soundCloudHosts: fixtures?.stringArray(forKey: "test.soundcloudHosts") ?? [],
                             redditHosts: fixtures?.stringArray(forKey: "test.redditHosts") ?? [])
        adWalls = fixtures?.stringArray(forKey: "test.adWallHosts") ?? []
    }
}

// The ad blocker. The built-in list is prepared at launch. Tabs can also
// have a second list with the rules their user added in Settings.
//
// A content rule list is enforced inside WebKit's networking, before a request
// is made and before a stylesheet is applied, so this costs nothing at run time
// in the way a JavaScript blocker does. Local responses for custom rules
// are installed only on matching sites (FilterResponses).

@MainActor
final class Shield: ObservableObject {
    private let store: WKContentRuleListStore?
    private let settings: UserDefaults

    let sites: FilteringSites

    init(store: WKContentRuleListStore?, settings: UserDefaults, sites: FilteringSites = .init()) {
        self.sites = sites
        self.store = store
        self.settings = settings
        paused = Set(settings.stringArray(forKey: "shield.paused") ?? [])
    }

    private(set) var list: WKContentRuleList?
    private var customLists: [WKContentRuleList] = []
    private var responses = FilterResponses()
    private let responding = NSHashTable<WKWebView>.weakObjects()
    private var preparation: Task<Void, Never>?
    private var restoringCustomFilters = false

    deinit { preparation?.cancel() }

    // The list is prepared in the background at launch, and a page that
    // starts loading before it is ready makes its first requests without
    // it: the controller gets the list a moment later, after the ad and
    // tracker requests have gone. The tab restored in front started loading
    // 50–150 ms before the list was ready. So the first loads wait for it,
    // at most a second, once per launch: after that nothing waits, even on
    // Try again in Settings.
    private var launchGate: LoadGate?
    private var launchLimit: AnyCancellable?
    private var settled = false

    /// A single deadline measured from the first waiting page. Closing
    /// that page neither restarts the clock nor holds other pages up.
    var readyForLoad: AnyPublisher<Void, Never> {
        guard !settled, enabled, preparation != nil || restoringCustomFilters else { return LoadGate.ready }
        if let launchGate { return launchGate.signal }
        let gate = LoadGate()
        launchGate = gate
        launchLimit = Just(()).delay(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.release() }
        return gate.signal
    }

    func setRestoringCustomFilters(_ restoring: Bool) {
        guard restoring != restoringCustomFilters else { return }
        restoringCustomFilters = restoring
        releaseIfReady()
    }

    private func releaseIfReady() {
        if preparation == nil && !restoringCustomFilters { release() }
    }

    private func release() {
        settled = true
        launchLimit = nil
        let gate = launchGate
        launchGate = nil
        gate?.open()
    }

    /// Set the one time compiling the list didn't work. The toggle in
    /// Settings can say "on" all it wants; nothing is actually blocked until
    /// this is nil, so it is the one thing worth telling a person about
    /// rather than failing the quiet way a missing ad is quiet.
    @Published private(set) var trouble: String?

    /// On unless somebody said otherwise. Every tab's controller is told when
    /// this changes, so it takes effect on the next request rather than the
    /// next launch.
    var enabled = true

    /// Sites it is off for — the ones it broke. A checkout that never
    /// finishes, a video that never starts: switching off here, for this site,
    /// beats switching off everywhere and forgetting to switch back.
    @Published private(set) var paused: Set<String>

    static func normalizedHost(_ text: String) -> String? {
        SiteAccess.host(from: text)
    }

    func blocks(_ host: String?) -> Bool { enabled && !isPaused(on: host) }

    func isPaused(on host: String?) -> Bool {
        guard let host else { return false }
        return paused.contains { Self.matches($0, host: host) }
    }

    private static func matches(_ site: String, host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host == site { return true }
        // Single-label hosts can be paused exactly, never as a suffix.
        return site.contains(".") && host.hasSuffix("." + site)
    }

    func pause(_ host: String, _ off: Bool) {
        var sites = paused
        if off { sites.insert(host) } else { sites.remove(host) }
        savePaused(sites)
    }

    func resumeBlocking(on host: String) {
        savePaused(paused.filter { !Self.matches($0, host: host) })
    }

    private func savePaused(_ sites: Set<String>) {
        guard sites != paused else { return }
        paused = sites
        settings.set(sites.sorted(), forKey: "shield.paused")
        apply()
    }

    private final class Page {
        var host: String?
        var builtIn: WKContentRuleList?
        var custom: [WKContentRuleList] = []
    }

    private let pages = NSMapTable<WKUserContentController, Page>.weakToStrongObjects()

    /// The tab keeps the host of the last main-frame navigation decision, even
    /// when a rule list is still compiling or its current URL hasn't changed.
    func tune(_ controller: WKUserContentController, for host: String?) {
        let page = pages.object(forKey: controller) ?? Page()
        page.host = host
        pages.setObject(page, forKey: controller)
        set(controller, page: page, on: enabled && !isPaused(on: host))
    }

    private func set(_ controller: WKUserContentController, page: Page, on: Bool) {
        let builtIn = on ? list : nil
        let custom = on ? customLists : []
        if page.builtIn !== builtIn {
            if let old = page.builtIn { controller.remove(old) }
            if let builtIn { controller.add(builtIn) }
            page.builtIn = builtIn
        }
        if !page.custom.elementsEqual(custom, by: { $0 === $1 }) {
            page.custom.forEach { controller.remove($0) }
            custom.forEach { controller.add($0) }
            page.custom = custom
        }
    }

    func responseScript(for url: URL?, in web: WKWebView) -> WKUserScript? {
        guard enabled, let url, url.scheme == "https" || url.scheme == "http",
              let host = url.host()?.lowercased(), !isPaused(on: host),
              let source = responses.script(for: host) else { return nil }
        responding.add(web)
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }

    private func disableResponses(in web: WKWebView) {
        // A page may have saved the wrapper. Retire it without replacing
        // whatever the site has since assigned to window.fetch.
        web.evaluateJavaScript("window.dispatchEvent(new Event('search-disable-filter-responses'))", completionHandler: nil)
        responding.remove(web)
    }

    func setCustomList(_ lists: [WKContentRuleList], responses: FilterResponses = FilterResponses()) {
        if self.responses != responses {
            for web in responding.allObjects { disableResponses(in: web) }
            self.responses = responses
        }
        guard !customLists.elementsEqual(lists, by: { $0 === $1 }) else { return }
        customLists = lists
        apply()
    }

    /// Whether the player's requests ask for a video with no ad schedule
    /// (#2028, see `ask` in the page script). On unless the hidden setting
    /// `shield.youtubeAsk` says false, so it can be turned off on its own,
    /// leaving the rest of Shield's YouTube handling as it was, should
    /// YouTube start refusing it.
    var asksYouTube: Bool {
        settings.object(forKey: "shield.youtubeAsk") as? Bool ?? true
    }

    func compile() {
        guard list == nil, preparation == nil else { return }
        guard let store else {
            trouble = "WebKit has nowhere to compile it"
            return
        }
        trouble = nil
        // Start concurrently with the rest of launch. No browser or WebKit
        // object enters the worker. The task below closes the navigation
        // gate synchronously, before compile() returns.
        let worker = Task.detached(priority: .userInitiated) { [rules = sites.rules] in
            PreparedRules(rules)
        }
        preparation = Task { [weak self] in
            let source = await worker.value
            guard !Task.isCancelled else { return }
            guard let source else {
                self?.failed("Couldn't build the block list")
                return
            }
            do {
                guard let compiled = try await source.lookupOrCompile(in: store) else {
                    self?.failed("Compiling the block list failed")
                    return
                }
                guard !Task.isCancelled else { return }
                self?.ready(compiled)
                // Other consumers of WebKit's store include extensions
                // and custom lists. Reclaim only older built-in lists.
                for old in await store.availableIdentifiers() ?? []
                    where old != source.identifier && !old.hasPrefix(CustomFilters.identifierPrefix)
                        && (old == "office-shield" || old.hasPrefix("office-shield-")) {
                    try? await store.removeContentRuleList(forIdentifier: old)
                }
            } catch {
                self?.failed(error.localizedDescription)
            }
        }
    }

    private func failed(_ message: String) {
        preparation = nil
        trouble = message
        releaseIfReady()
    }

    private func ready(_ compiled: WKContentRuleList) {
        preparation = nil
        list = compiled
        // Tabs that opened while this was still preparing get it now.
        apply()
        releaseIfReady()
    }

    /// The site a page's controller is tuned for, and whether the blocker
    /// has it at all: a page it never had blocks nothing (#2660).
    func tuned(_ controller: WKUserContentController) -> (watched: Bool, host: String?) {
        let page = pages.object(forKey: controller)
        return (page != nil, page?.host)
    }

    /// Register new tabs even if neither list is ready yet.
    func protect(_ controller: WKUserContentController) {
        tune(controller, for: pages.object(forKey: controller)?.host)
    }

    /// Reuse each controller's main-frame host across all windows and spaces.
    func apply() {
        for web in responding.allObjects where !enabled || isPaused(on: web.url?.host()) {
            disableResponses(in: web)
        }
        for controller in pages.keyEnumerator().allObjects.compactMap({ $0 as? WKUserContentController }) {
            guard let page = pages.object(forKey: controller) else { continue }
            set(controller, page: page, on: enabled && !isPaused(on: page.host))
        }
    }
}

/// Only the encoded source and identity cross back to WebKit. The temporary
/// dictionaries, sorting and hash calculation stay off the main actor.
private struct PreparedRules: Sendable {
    let json: String
    let identifier: String

    init?(_ rules: BuiltInRules) {
        guard let data = try? rules.encoded() else { return nil }
        json = String(decoding: data, as: UTF8.self)
        identifier = "office-shield-" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    func lookupOrCompile(in store: WKContentRuleListStore) async throws -> WKContentRuleList? {
        if let found = try? await store.contentRuleList(forIdentifier: identifier) { return found }
        return try await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json)
    }
}
