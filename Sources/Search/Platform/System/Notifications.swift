import AppKit
import SitePermissions
import UserNotifications
import WebKit

// Web notifications (#328).
//
// A site asks, and you answer on a card over its own page, as for the camera
// (see Browser.askedForNotifications); the answer is kept per origin with
// the others, under "capture.", and Forget choices takes it back. A private
// tab is never asked and keeps nothing: it is simply refused.
//
// What a site then sends is posted as a Mac notification, named by the site
// and wearing its icon. A click brings the site's tab back to the front, and
// the click or the dismissal goes back to the page's service worker, as in
// Chrome. WebKit hands the notifications of a service worker to the data
// store's delegate — not public, but asked for by name here, and if it isn't
// there nothing is posted and nothing breaks.
//
// A test run posts nothing: a real notification would land on the screen of
// whoever is working beside it. It keeps what it would have posted, for the
// bench.

@MainActor
final class SiteNotifications: NSObject {
    private let preferences: Preferences
    fileprivate weak var windows: Browsers?
    fileprivate let deliver: Bool
    private(set) lazy var pages = PageNotifications(recipient: self)

    init(preferences: Preferences, windows: Browsers?, deliver: Bool) {
        self.preferences = preferences
        self.windows = windows
        self.deliver = deliver
    }

    /// The tab that sent a notification, in its info: written when it is
    /// posted and read when it is clicked.
    static let senderKey = "search.tab"

    /// What a test run would have posted, newest last.
    private(set) var recorded: [[String: String]] = []

    /// The store each shown notification came from, for its click.
    fileprivate var stores: [String: WKWebsiteDataStore] = [:]
    private var authorized = false

    // MARK: - choices

    static func key(_ origin: String) -> String { "capture.\(origin)|notifications" }

    /// Every origin answered, allowed or not.
    var choices: [String: Bool] {
        var out: [String: Bool] = [:]
        for (key, value) in preferences.store.dictionaryRepresentation()
        where key.hasPrefix("capture.") && key.hasSuffix("|notifications") {
            guard let allowed = value as? Bool else { continue }
            out[String(key.dropFirst("capture.".count).dropLast("|notifications".count))] = allowed
        }
        return out
    }

    /// A single delivery must not rebuild every permission in the domain.
    fileprivate func permits(_ origin: String) -> Bool {
        on && (preferences.store.object(forKey: Self.key(origin)) as? Bool) == true
    }

    // MARK: - WebKit

    /// Made the delegate of a store its tabs use (never a private tab's).
    func attach(_ store: WKWebsiteDataStore) {
        let setter = NSSelectorFromString("set_delegate:")
        guard store.responds(to: setter) else { return }
        store.perform(setter, with: self)
        if deliver, UNUserNotificationCenter.current().delegate == nil {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    /// The first site allowed: macOS asks, once, whether Search may notify.
    func authorize() {
        guard deliver, !authorized else { return }
        authorized = true
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        let site = UNNotificationCategory(identifier: "site", actions: [], intentIdentifiers: [], options: [.customDismissAction])
        UNUserNotificationCenter.current().setNotificationCategories([site])
    }

    fileprivate var on: Bool { preferences.siteNotifications }

    /// WebKit asks, as a store opens, what each site was told.
    @objc(notificationPermissionsForWebsiteDataStore:)
    func permissions(_ store: WKWebsiteDataStore) -> NSDictionary {
        let choices = on ? self.choices : [:]
        return choices.mapValues { NSNumber(value: $0) } as NSDictionary
    }

    /// A service worker's notification.
    @objc(websiteDataStore:showNotification:)
    func show(_ store: WKWebsiteDataStore, notification data: NSObject) {
        let text = { (key: String) in (data.responds(to: NSSelectorFromString(key)) ? data.value(forKey: key) as? String : nil) ?? "" }
        let origin = text("origin")
        // Only an origin you allowed, and only while the switch is on.
        guard permits(origin) else { return }
        let id = (data.responds(to: NSSelectorFromString("identifier")) ? data.value(forKey: "identifier") as? NSObject : nil)
            .map { "\($0)" } ?? UUID().uuidString
        let dictionary = data.responds(to: NSSelectorFromString("dictionaryRepresentation"))
            ? data.perform(NSSelectorFromString("dictionaryRepresentation"))?.takeUnretainedValue() as? NSDictionary : nil
        stores[id] = store
        post(id: id, title: text("title"), body: text("body"), origin: origin, tag: text("tag"),
             info: ["search.kind": "worker", "search.id": id, "search.origin": origin,
                    "search.data": dictionary ?? [:]])
    }

    /// What a service worker's getNotifications() finds.
    @objc(websiteDataStore:getDisplayedNotificationsForWorkerOrigin:completionHandler:)
    func displayed(_ store: WKWebsiteDataStore, origin: WKSecurityOrigin, completionHandler: @escaping @Sendable ([NSDictionary]) -> Void) {
        let site = !deliver ? nil : Browser.origin(origin.protocol, origin.host, origin.port)
        guard let site else { return completionHandler([]) }
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let found = delivered.compactMap { note -> NSDictionary? in
                let info = note.request.content.userInfo
                guard info["search.kind"] as? String == "worker", info["search.origin"] as? String == site else { return nil }
                return info["search.data"] as? NSDictionary
            }
            completionHandler(found)
        }
    }

    /// clients.openWindow() from a notification's click: a tab in the window
    /// in front, only for a web address.
    @objc(websiteDataStore:openWindow:fromServiceWorkerOrigin:completionHandler:)
    func openWindow(_ store: WKWebsiteDataStore, url: URL, origin: WKSecurityOrigin, completionHandler: @escaping (WKWebView?) -> Void) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), deliver, let windows else { return completionHandler(nil) }
        // A window whose space signs in with the worker's store: the page
        // it opens must be the same person's, not the front window's.
        let fits = windows.all.filter { !$0.isPopup && $0.directory.store(for: $0.spaceID) === store }
        guard let browser = fits.first(where: { $0 === windows.front && $0.isOpen }) ?? fits.last(where: \.isOpen) ?? fits.first
        else { return completionHandler(nil) }
        let tab = browser.open(url, foreground: true)
        windows.show(browser)
        completionHandler(tab.web)
    }

    // MARK: - posting

    func post(id: String, title: String, body: String, origin: String, tag: String, info: [String: Any]) {
        guard deliver else {
            recorded.append(["title": title, "body": body, "origin": origin, "tag": tag, "kind": info["search.kind"] as? String ?? "",
                             "tab": info[SiteNotifications.senderKey] as? String ?? ""])
            return
        }
        let content = UNMutableNotificationContent()
        var info = info
        info["search.key"] = id
        content.title = title
        content.body = body
        let url = URL(string: origin)
        content.subtitle = url.map(SiteCard.site) ?? origin
        content.threadIdentifier = origin
        content.categoryIdentifier = "site"
        content.sound = .default
        content.userInfo = info
        if let host = url?.host(), let icon = windows?.pageServices.display.icons.cached(for: url),
           let file = SiteNotifications.iconFile(icon, host: host),
           let attachment = try? UNNotificationAttachment(identifier: "icon", url: file) {
            content.attachments = [attachment]
        }
        // A tag names a notification its site means to replace.
        let identifier = tag.isEmpty ? id : "tag|\(origin)|\(tag)"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    /// The site's icon as a file of its own each time: macOS moves an
    /// attachment's file into its own keeping.
    private static func iconFile(_ image: NSImage, host: String) -> URL? {
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Search notifications", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(host)-\(UUID().uuidString).png")
        return (try? png.write(to: file)) == nil ? nil : file
    }

    // MARK: - answered

    /// Clicked: the site's tab in front, and the click to its worker.
    func clicked(_ info: [AnyHashable: Any]) {
        guard deliver else { return }
        let key = info["search.key"] as? String
        let from = key.flatMap { stores.removeValue(forKey: $0) }
        bringForward(info, from: from)
        if info["search.kind"] as? String == "page", let id = (info["search.id"] as? String).flatMap(UInt64.init) {
            return pages.clicked(id)
        }
        guard info["search.kind"] as? String == "worker", let data = info["search.data"] as? NSDictionary else { return }
        guard let store = from ?? windows?.directory.websites.profile(Profile.personalID) else { return }
        SiteNotifications.tell(store, "_processPersistentNotificationClick:completionHandler:", data)
    }

    /// Dismissed: the worker hears its notification closed.
    func closed(_ info: [AnyHashable: Any]) {
        guard deliver else { return }
        let from = (info["search.key"] as? String).flatMap { stores.removeValue(forKey: $0) }
        if info["search.kind"] as? String == "page", let id = (info["search.id"] as? String).flatMap(UInt64.init) {
            return pages.closed(id)
        }
        guard info["search.kind"] as? String == "worker", let data = info["search.data"] as? NSDictionary else { return }
        guard let store = from ?? windows?.directory.websites.profile(Profile.personalID) else { return }
        SiteNotifications.tell(store, "_processPersistentNotificationClose:completionHandler:", data)
    }

    private typealias Deliver = @convention(c) (AnyObject, Selector, NSDictionary, @escaping @convention(block) (Bool) -> Void) -> Void

    private static func tell(_ store: WKWebsiteDataStore, _ name: String, _ data: NSDictionary) {
        let selector = NSSelectorFromString(name)
        guard store.responds(to: selector), let method = class_getMethodImplementation(type(of: store), selector) else { return }
        unsafeBitCast(method, to: Deliver.self)(store, selector, data) { _ in }
    }

    private func bringForward(_ info: [AnyHashable: Any], from store: WKWebsiteDataStore?) {
        guard let windows, let (browser, tab) = SiteNotifications.tabToBringForward(info, from: store, among: windows.all) else { return }
        browser.select(tab, taking: true)
        windows.show(browser)
        NSApp.activate()
    }

    /// The tab showing the site to bring to the front: the one that sent the
    /// notification, while it is still there, then one signed in with the
    /// store the notification came from if there is one, never a private tab.
    /// A service worker's notification names no tab, and the one named from
    /// before a restart is gone: tab ids don't outlive a launch.
    static func tabToBringForward(_ info: [AnyHashable: Any], from store: WKWebsiteDataStore?, among browsers: [Browser]) -> (Browser, Tab)? {
        let origin = info["search.origin"] as? String ?? ""
        let sender = (info[senderKey] as? String).flatMap(UUID.init(uuidString:))
        let found = browsers.filter { !$0.isPopup }.flatMap { browser in
            browser.tabs.filter { tab in
                guard !tab.shy, tab.store.isPersistent, let url = tab.address, let scheme = url.scheme, let host = url.host() else { return false }
                return Browser.origin(scheme, host, url.port ?? 0) == origin
            }.map { (browser, $0) }
        }
        // Failing the store, a tab of the same profile: never one of another
        // profile, signed in as someone else (see Profiles.swift). The sender
        // answers to this too: moved since, it may be signed in differently.
        func sameProfile(_ pair: (Browser, Tab)) -> Bool {
            guard let store else { return true }
            let browser = pair.0
            return browser.directory.stores(of: browser.profileID).contains { $0 === store }
        }
        return found.first(where: { $0.1.id == sender && ($0.1.store === store || sameProfile($0)) })
            ?? found.first(where: { $0.1.store === store })
            ?? found.first(where: sameProfile)
    }
}

/// UNNotificationContent carries property-list values. Take ownership of
/// the bytes before the callback yields. The worker dictionary can include
/// binary data and dates, and must survive a round trip without JSON.
struct SiteNotificationPayload: Sendable {
    private let data: Data

    init?(_ info: [AnyHashable: Any]) {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0) else { return nil }
        self.data = data
    }

    var info: [AnyHashable: Any]? {
        try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [AnyHashable: Any]
    }
}

extension SiteNotifications: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let payload = SiteNotificationPayload(response.notification.request.content.userInfo) else { return }
        let dismissed = response.actionIdentifier == UNNotificationDismissActionIdentifier
        await MainActor.run {
            guard let info = payload.info else { return }
            if dismissed { closed(info) } else { clicked(info) }
        }
    }
}

extension SiteNotifications: ObservableObject {}

// MARK: - a page's own notifications
//
// `new Notification(…)` from a page (no service worker) reaches the app only
// through WebKit's C notification provider: a table of callbacks set on the
// process pool's notification manager. Its functions are exported but not
// declared anywhere Swift can see, so they are looked up by name; if one is
// missing, no provider is set, and a page's notification is shown nowhere,
// as before. A service worker's still come through the store's delegate.

private typealias Ref = UnsafeMutableRawPointer

/// WebKit's C functions, each looked up by name.
private struct WebKitC {
    let pageContext: @convention(c) (Ref) -> Ref?
    let manager: @convention(c) (Ref) -> Ref?
    let setProvider: @convention(c) (Ref, UnsafeRawPointer) -> Void
    let title: @convention(c) (Ref) -> Ref?
    let body: @convention(c) (Ref) -> Ref?
    let tag: @convention(c) (Ref) -> Ref?
    let id: @convention(c) (Ref) -> UInt64
    let origin: @convention(c) (Ref) -> Ref?
    let originString: @convention(c) (Ref) -> Ref?
    let cfString: @convention(c) (CFAllocator?, Ref) -> Unmanaged<CFString>?
    let didShow: @convention(c) (Ref, UInt64) -> Void
    let didClick: @convention(c) (Ref, UInt64) -> Void
    let didClose: @convention(c) (Ref, Ref) -> Void
    let uint64: @convention(c) (UInt64) -> Ref?
    let uint64Value: @convention(c) (Ref) -> UInt64
    let array: @convention(c) (UnsafeMutablePointer<Ref?>, Int) -> Ref?
    let arraySize: @convention(c) (Ref) -> Int
    let arrayItem: @convention(c) (Ref, Int) -> Ref?
    let dictionary: @convention(c) () -> Ref?
    let setItem: @convention(c) (Ref, Ref, Ref) -> Bool
    let boolean: @convention(c) (Bool) -> Ref?
    let string: @convention(c) (CFString) -> Ref?
    let release: @convention(c) (Ref) -> Void
    /// Optional: a service worker's notification, which the store's
    /// delegate posts, is left alone here.
    let persistent: (@convention(c) (Ref) -> Bool)?

    static let loaded: WebKitC? = {
        let webkit = dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW)
        func f<T>(_ name: String) -> T? { dlsym(webkit, name).map { unsafeBitCast($0, to: T.self) } }
        guard let pageContext: @convention(c) (Ref) -> Ref? = f("WKPageGetContext"),
              let manager: @convention(c) (Ref) -> Ref? = f("WKContextGetNotificationManager"),
              let setProvider: @convention(c) (Ref, UnsafeRawPointer) -> Void = f("WKNotificationManagerSetProvider"),
              let title: @convention(c) (Ref) -> Ref? = f("WKNotificationCopyTitle"),
              let body: @convention(c) (Ref) -> Ref? = f("WKNotificationCopyBody"),
              let tag: @convention(c) (Ref) -> Ref? = f("WKNotificationCopyTag"),
              let id: @convention(c) (Ref) -> UInt64 = f("WKNotificationGetID"),
              let origin: @convention(c) (Ref) -> Ref? = f("WKNotificationGetSecurityOrigin"),
              let originString: @convention(c) (Ref) -> Ref? = f("WKSecurityOriginCopyToString"),
              let cfString: @convention(c) (CFAllocator?, Ref) -> Unmanaged<CFString>? = f("WKStringCopyCFString"),
              let didShow: @convention(c) (Ref, UInt64) -> Void = f("WKNotificationManagerProviderDidShowNotification"),
              let didClick: @convention(c) (Ref, UInt64) -> Void = f("WKNotificationManagerProviderDidClickNotification"),
              let didClose: @convention(c) (Ref, Ref) -> Void = f("WKNotificationManagerProviderDidCloseNotifications"),
              let uint64: @convention(c) (UInt64) -> Ref? = f("WKUInt64Create"),
              let uint64Value: @convention(c) (Ref) -> UInt64 = f("WKUInt64GetValue"),
              let array: @convention(c) (UnsafeMutablePointer<Ref?>, Int) -> Ref? = f("WKArrayCreate"),
              let arraySize: @convention(c) (Ref) -> Int = f("WKArrayGetSize"),
              let arrayItem: @convention(c) (Ref, Int) -> Ref? = f("WKArrayGetItemAtIndex"),
              let dictionary: @convention(c) () -> Ref? = f("WKMutableDictionaryCreate"),
              let setItem: @convention(c) (Ref, Ref, Ref) -> Bool = f("WKDictionarySetItem"),
              let boolean: @convention(c) (Bool) -> Ref? = f("WKBooleanCreate"),
              let string: @convention(c) (CFString) -> Ref? = f("WKStringCreateWithCFString"),
              let release: @convention(c) (Ref) -> Void = f("WKRelease")
        else { return nil }
        return WebKitC(pageContext: pageContext, manager: manager, setProvider: setProvider, title: title, body: body, tag: tag,
                       id: id, origin: origin, originString: originString, cfString: cfString, didShow: didShow,
                       didClick: didClick, didClose: didClose, uint64: uint64, uint64Value: uint64Value, array: array,
                       arraySize: arraySize, arrayItem: arrayItem, dictionary: dictionary, setItem: setItem,
                       boolean: boolean, string: string, release: release,
                       persistent: f("WKNotificationGetIsPersistent"))
    }()

    /// A WKString copied out, and the copy let go.
    func text(_ copied: Ref?) -> String {
        guard let copied else { return "" }
        defer { release(copied) }
        return cfString(nil, copied)?.takeRetainedValue() as String? ?? ""
    }

    /// A WKArray of one notification id.
    func ids(_ id: UInt64) -> Ref? {
        guard let one = uint64(id) else { return nil }
        defer { release(one) }
        var items: [Ref?] = [one]
        return array(&items, 1)
    }
}

/// The pages' own path, set once per notification manager.
@MainActor
final class PageNotifications {
    private weak var recipient: SiteNotifications?
    private weak var provider: WebKitProvider<PageNotifications>?

    init(recipient: SiteNotifications) { self.recipient = recipient }

    /// Only the pages of the owning application may attach this provider.
    /// A second application's registration must leave the first intact.
    @discardableResult
    func provide(_ web: WKWebView) -> Bool {
        guard let c = WebKitC.loaded, let page = Self.page(of: web), let context = c.pageContext(page),
              let pool = recipient?.windows?.pageServices.processes.pool,
              context == Unmanaged.passUnretained(pool).toOpaque(), let manager = c.manager(context) else { return false }
        if provider?.pool === pool { return true }

        // WKNotificationProviderV0, in the order declared by WebKit.
        let show: @convention(c) (Ref?, Ref?, UnsafeRawPointer?) -> Void = { page, note, info in
            guard let page, let note else { return }
            MainActor.assumeIsolated { WebKitProvider<PageNotifications>.client(info)?.owner?.show(page, note) }
        }
        let cancel: @convention(c) (Ref?, UnsafeRawPointer?) -> Void = { note, info in
            guard let note else { return }
            MainActor.assumeIsolated { WebKitProvider<PageNotifications>.client(info)?.owner?.cancel(note) }
        }
        let ignored: @convention(c) (Ref?, UnsafeRawPointer?) -> Void = { _, _ in }
        let permissions: @convention(c) (UnsafeRawPointer?) -> Ref? = { info in
            // Handed across as an address: the dictionary is WebKit's from here.
            UnsafeMutableRawPointer(bitPattern: MainActor.assumeIsolated {
                let owner = WebKitProvider<PageNotifications>.client(info)?.owner
                return (owner?.permissions() ?? WebKitC.loaded?.dictionary()).map { UInt(bitPattern: $0) } ?? 0
            })
        }
        let clear: @convention(c) (Ref?, UnsafeRawPointer?) -> Void = { ids, info in
            guard let ids else { return }
            MainActor.assumeIsolated { WebKitProvider<PageNotifications>.client(info)?.owner?.clear(ids) }
        }
        let callbacks: [UnsafeRawPointer] = [
            unsafeBitCast(show, to: UnsafeRawPointer.self), unsafeBitCast(cancel, to: UnsafeRawPointer.self),
            unsafeBitCast(ignored, to: UnsafeRawPointer.self), unsafeBitCast(ignored, to: UnsafeRawPointer.self),
            unsafeBitCast(ignored, to: UnsafeRawPointer.self), unsafeBitCast(permissions, to: UnsafeRawPointer.self),
            unsafeBitCast(clear, to: UnsafeRawPointer.self),
        ]
        let link = WebKitProvider(self, in: pool, version: 0, callbacks: callbacks)
        provider = link
        c.setProvider(manager, link.table)
        return true
    }

    private typealias PageRef = @convention(c) (AnyObject, Selector) -> Ref?

    private static func page(of web: WKWebView) -> Ref? {
        let selector = NSSelectorFromString("_pageRefForTransitionToWKWebView")
        guard web.responds(to: selector), let method = class_getMethodImplementation(type(of: web), selector) else { return nil }
        return unsafeBitCast(method, to: PageRef.self)(web, selector)
    }

    private static func origin(of note: Ref, _ c: WebKitC) -> String {
        guard let origin = c.origin(note), let url = URL(string: c.text(c.originString(origin))),
              let scheme = url.scheme, let host = url.host() else { return "" }
        return Browser.origin(scheme, host, url.port ?? 0)
    }

    /// What a page's notification carries for its click, with the tab that
    /// sent it: several tabs can show one site. A page in no tab names none.
    static func info(id: UInt64, origin: String, web: WKWebView, among browsers: [Browser]) -> [String: Any] {
        let sender = browsers.lazy.compactMap { $0.anyTab(for: web) }.first
        return ["search.kind": "page", "search.id": String(id), "search.origin": origin,
                SiteNotifications.senderKey: sender?.id.uuidString ?? ""]
    }

    private func show(_ page: Ref, _ note: Ref) {
        guard let c = WebKitC.loaded, c.persistent?(note) != true,
              let context = c.pageContext(page), let manager = c.manager(context) else { return }
        let origin = Self.origin(of: note, c)
        // Only a site you allowed, while the switch is on, and never from a
        // private tab, which shares the process pool but keeps nothing.
        let web = recipient?.windows?.pageServices.views.allObjects.first { Self.page(of: $0) == page }
        guard let sites = recipient, sites.permits(origin),
              let web, web.configuration.websiteDataStore.isPersistent else { return }
        let id = c.id(note)
        sites.post(id: "page|\(id)", title: c.text(c.title(note)), body: c.text(c.body(note)),
                   origin: origin, tag: c.text(c.tag(note)),
                   info: Self.info(id: id, origin: origin, web: web, among: sites.windows?.all ?? []))
        shown.insert(id)
        sites.stores["page|\(id)"] = web.configuration.websiteDataStore
        c.didShow(manager, id)
    }

    /// Only ids are kept. Resolve the manager while the pool is alive,
    /// including for a click that arrives after its tab closed.
    private var shown: Set<UInt64> = []

    /// notification.close() from the page.
    private func cancel(_ note: Ref) {
        guard let c = WebKitC.loaded else { return }
        let id = c.id(note)
        forget(id)
        recipient?.stores["page|\(id)"] = nil
        closed(id)
    }

    /// Notifications WebKit is done with (their page went away).
    private func clear(_ ids: Ref) {
        guard let c = WebKitC.loaded else { return }
        for index in 0..<c.arraySize(ids) {
            guard let item = c.arrayItem(ids, index) else { continue }
            let id = c.uint64Value(item)
            forget(id)
            shown.remove(id)
            recipient?.stores["page|\(id)"] = nil
        }
    }

    private func forget(_ id: UInt64) {
        guard recipient?.deliver == true else { return }
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let gone = delivered.filter { $0.request.content.userInfo["search.id"] as? String == String(id)
                && $0.request.content.userInfo["search.kind"] as? String == "page" }.map(\.request.identifier)
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: gone)
        }
    }

    /// What each site was told, as WebKit asks for it (handed over, not kept).
    private func permissions() -> Ref? {
        guard let c = WebKitC.loaded, let dictionary = c.dictionary() else { return nil }
        guard let sites = recipient, sites.on else { return dictionary }
        for (origin, allowed) in sites.choices {
            guard let key = c.string(origin as CFString), let value = c.boolean(allowed) else { continue }
            _ = c.setItem(dictionary, key, value)
            c.release(key)
            c.release(value)
        }
        return dictionary
    }

    func clicked(_ id: UInt64) {
        guard shown.contains(id), let c = WebKitC.loaded, let pool = provider?.pool,
              let manager = c.manager(Unmanaged.passUnretained(pool).toOpaque()) else { return }
        withExtendedLifetime(pool) { c.didClick(manager, id) }
    }

    func closed(_ id: UInt64) {
        guard shown.remove(id) != nil, let c = WebKitC.loaded, let pool = provider?.pool,
              let manager = c.manager(Unmanaged.passUnretained(pool).toOpaque()), let ids = c.ids(id) else { return }
        withExtendedLifetime(pool) { c.didClose(manager, ids) }
        c.release(ids)
    }
}
