import AppKit
import Combine
import WebKit

@MainActor
protocol NetworkStartup {
    func prepareNetwork()
}

/// Only this application's persistent WebKit stores participate in policy
/// changes. Queuing a change before first input must not wake the network
/// process or retain a profile that was deleted in the meantime.
@MainActor
final class WebsiteNetwork: PageLoadPrerequisite, NetworkStartup {
    private let stores: WebsiteStores
    private let restore = PassthroughSubject<WKWebsiteDataStore, Never>()
    var restorations: AnyPublisher<WKWebsiteDataStore, Never> { restore.eraseToAnyPublisher() }
    private var creation: AnyCancellable?
    private var preference: AnyCancellable?

    init(stores: WebsiteStores) {
        self.stores = stores
        creation = stores.created.sink { [weak self] store in
            guard let self else { return }
            if keepsSignIns { followSignIns(store) } else { followCookies(store) }
        }
    }

    func follow(_ choices: AnyPublisher<Bool, Never>) {
        preference = choices.removeDuplicates().sink { [weak self] in self?.keepsSignIns = $0 }
        stores.all.forEach(followCookies)
    }

    /// Settings › Privacy › Prevent cross-site tracking, turned off. WebKit's
    /// tracking prevention, as in Safari, clears what a site it has seen
    /// redirect you — a sign-in through Google or Apple, say — left in local
    /// storage once you haven't opened it for a week or a month of use, and a
    /// site it counts as a tracker loses its cookies too: you are signed out.
    /// Turned off, that stops, and so does the rest of it: a site framed in
    /// another gets its cookies again, so trackers can follow you across
    /// sites, as in Chrome. On unless turned off; until then its flag is not
    /// touched.
    private(set) var keepsSignIns = false {
        didSet {
            guard keepsSignIns != oldValue else { return }
            stores.all.forEach(followSignIns)
        }
    }

    /// The switch through a name outside the public framework — Safari's
    /// "Prevent cross-site tracking" is the same one.
    private func followSignIns(_ store: WKWebsiteDataStore) {
        guard networking else { owedSignIns.add(store); return }
        followCookies(store)
        let set = NSSelectorFromString("_setResourceLoadStatisticsEnabled:")
        guard store.responds(to: set) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(store.method(for: set), to: Setter.self)(store, set, !keepsSignIns)
    }

    /// Overlapping writes for a store share a signal. Each WebKit completion
    /// (or its timeout) retires just that write, even if the callback is late.
    @MainActor
    private final class PolicyWrites {
        let gate = LoadGate()
        var outstanding: [UUID: AnyCancellable] = [:]
    }

    private var writes: [ObjectIdentifier: PolicyWrites] = [:]

    func beforeLoad(in store: WKWebsiteDataStore) -> AnyPublisher<Void, Never> {
        writes[ObjectIdentifier(store)]?.gate.signal ?? LoadGate.ready
    }

    /// Off, the store's cookie policy is Always too: left as it was, it took
    /// cookies only from the page's own site, and a site framed in another —
    /// a Kaltura video in a Brightspace course — still got none. WebKit keeps
    /// the policy with the store, so it is set back when the switch is on, and
    /// at launch for every store, which an earlier run may have left at Always.
    private func followCookies(_ store: WKWebsiteDataStore) {
        guard networking else { owedCookies.add(store); return }
        // Its session cookies from the last run, before the first page is
        // loaded into it (SessionCookies.swift).
        restore.send(store)
        let jar = store.httpCookieStore
        let policy = NSSelectorFromString("_setCookieAcceptPolicy:completionHandler:")
        guard jar.responds(to: policy) else { return }
        typealias Policy = @convention(c) (AnyObject, Selector, UInt, @escaping @convention(block) () -> Void) -> Void
        let accept: HTTPCookie.AcceptPolicy = keepsSignIns ? .always : .onlyFromMainDocumentDomain
        let id = ObjectIdentifier(store)
        let batch = writes[id] ?? PolicyWrites()
        writes[id] = batch
        let ticket = UUID()
        let reply = PassthroughSubject<Void, Never>()
        batch.outstanding[ticket] = reply.firstSignal(within: SessionCookies.restoreWait)
            .sink { [weak self, weak batch] in
                guard let self, let batch, writes[id] === batch else { return }
                batch.outstanding[ticket] = nil
                guard batch.outstanding.isEmpty else { return }
                writes[id] = nil
                batch.gate.open()
            }
        unsafeBitCast(jar.method(for: policy), to: Policy.self)(jar, policy, accept.rawValue) {
            DispatchQueue.main.async { reply.send(()) }
        }
    }

    /// Whether anything has needed WebKit's network process yet. Telling a
    /// store its cookie policy starts that process, and it was told at
    /// launch: a browser at rest on a new tab ran com.apple.WebKit.Networking
    /// (5.7 MB) for nothing. Until a page is restored at launch, the first
    /// click or key (`prepareOnFirstInput`), a link from another app, the
    /// first page view, an extension's loading or a download (`prepareNetwork()`),
    /// what the stores are to be told waits here, and is told then, before
    /// anything loads into them.
    private(set) var networking = false
    private let owedCookies = NSHashTable<WKWebsiteDataStore>.weakObjects()
    private let owedSignIns = NSHashTable<WKWebsiteDataStore>.weakObjects()

    /// Called before anything is loaded into a website store: from then on
    /// stores are told at once, and those that waited are told now.
    func prepareNetwork() {
        guard !networking else { return }
        networking = true
        firstInput = nil
        // A retained WKWebView may outlive a deleted profile. Only the
        // current directory can authorize a restore, and only once.
        for store in stores.all {
            if owedSignIns.contains(store) { followSignIns(store) }
            else if owedCookies.contains(store) { followCookies(store) }
            else { restore.send(store) }
        }
        owedSignIns.removeAllObjects()
        owedCookies.removeAllObjects()
    }

    /// Started cold with the first page, WebKit's network process held it
    /// back about 110 ms (the page's own process waits for it before it can
    /// start), so it is started at the first sign of one coming: a click or
    /// a key anywhere in Search, ahead of the button's release or the Return
    /// that loads it. A browser left alone on its new tab never starts it.
    /// Measured (Tests/mem_at_rest.py --page): typed into the new tab, the
    /// first page is as quick as before; asked for with no click or key
    /// first (a link from another app, an agent), it is ~110 ms later, once.
    private var firstInput: AnyCancellable?

    func prepareOnFirstInput() {
        guard !networking, firstInput == nil else { return }
        let token = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.prepareNetwork() }
            return event
        }
        if let token { firstInput = AnyCancellable { NSEvent.removeMonitor(token) } }
    }
}
