import WebKit

enum Web {
    /// Where Search's own page scripts run, and where their messages come
    /// from: a world of their own beside the page's. They see the same page,
    /// and the page sees none of them — no variable of theirs, and no
    /// `window.webkit`, which Safari never shows a page and which sites read
    /// as an app's embedded web view rather than a browser. Google answered
    /// that with a CAPTCHA every few searches, and refused sign-ins as "not
    /// secure" (24 Sep 2026). Only Search's passkey patch has to stand in
    /// the page's own world, and nothing there leads back to it.
    @MainActor static let world = WKContentWorld.world(name: "Search")

    /// Every handler of Search's taken off a controller: in its own world,
    /// and in the page's, where they all were before 24 Sep 2026 — a tab
    /// opened by a link inherits its opener's configuration, handlers
    /// included, and registering a name twice is a hard crash.
    @MainActor static func release(_ controller: WKUserContentController) {
        WebMIDI.uninstall(from: controller)
        for name in [ScrollRelay.name, VeilRelay.name, FormRelay.name, ImageRelay.name, MediaKeys.name,
                     StoreRelay.name, PasskeyRelay.name, MiddleRelay.name, IconRelay.name, PopupGestureRelay.name, DuskRelay.name,
                     TranslateRelay.name, PageDrafts.name, MeetPiPRelay.name, SelectionRelay.name, YouTubeAmbient.name,
                     CardRelay.name] {
            controller.removeScriptMessageHandler(forName: name, contentWorld: world)
            controller.removeScriptMessageHandler(forName: name, contentWorld: .page)
        }
        controller.removeScriptMessageHandler(forName: HoveredLink.name, contentWorld: .defaultClient)
    }

    /// What every view says it is after "AppleWebKit … (KHTML, like Gecko)"
    /// — web tabs and extension views alike (see Extensions.init).
    ///
    /// The version is the Safari this Mac's WebKit belongs to. A fixed number
    /// went out of date with every macOS, and the installed Safari's is not
    /// it either: Safari is updated on its own on the two macOS before the
    /// newest, with a WebKit of its own inside, while every other app keeps
    /// the one macOS came with. On macOS 26 with Safari 27.3, a page told
    /// "Safari 27.3" by an engine that is Safari 26's sent what the engine
    /// can't run: Google Sheets its WebAssembly calculator, which failed on
    /// the first cell edited (#2366).
    static let userAgentName = "Version/\(safariVersion) Safari/605.1.15"

    private static var safariVersion: String {
        let webKit = Bundle(for: WKWebView.self).infoDictionary?["CFBundleVersion"] as? String
        let os = ProcessInfo.processInfo.operatingSystemVersion
        for path in ["/System/Cryptexes/App/System/Applications/Safari.app", "/Applications/Safari.app"] {
            if let info = Bundle(path: path)?.infoDictionary, let version = info["CFBundleShortVersionString"] as? String {
                return safariVersion(installed: version, build: info["CFBundleVersion"] as? String, webKit: webKit, os: os)
            }
        }
        return safariVersion(installed: nil, build: nil, webKit: webKit, os: os)
    }

    /// The installed Safari's version while it runs on macOS's own WebKit,
    /// their builds then being of one release (21624.5.… both); otherwise,
    /// or where Safari can't be read, the Safari this macOS came with. That
    /// one can be a little under what its WebKit is: it gets a page older
    /// code that still runs, where over-claiming breaks it.
    nonisolated static func safariVersion(installed: String?, build: String?, webKit: String?, os: OperatingSystemVersion) -> String {
        func release(_ build: String?) -> [Int]? {
            let parts = (build ?? "").split(separator: ".").prefix(2).compactMap { Int($0) }
            return parts.count == 2 ? parts : nil
        }
        if let installed, let safari = release(build), let engine = release(webKit), !engine.lexicographicallyPrecedes(safari) {
            return installed
        }
        // From macOS 26 Safari shares its number; before, it was 3 ahead
        // (14 -> 17, 15 -> 18). The point release is macOS's, up to .6: the
        // ones after bring security fixes and no newer Safari.
        let major = os.majorVersion >= 26 ? os.majorVersion : os.majorVersion + 3
        return "\(major).\(min(os.minorVersion, 6))"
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
    static let pool: WKProcessPool = {
        let pool = WKProcessPool()
        SiteLocation.provide(pool)
        return pool
    }()

    static func configuration(shy: Bool = false, space: UUID? = nil, store: WKWebsiteDataStore? = nil) -> WKWebViewConfiguration {
        MainActor.assumeIsolated { PageServices.live.configuration(shy: shy, space: space, store: store) }
    }

    static var playback: WKAudiovisualMediaTypes { MainActor.assumeIsolated { PageServices.live.playback } }

    /// Every live page view, for preferences that apply across windows and for the bench.
    @MainActor static var pages: NSHashTable<PageView> { PageServices.live.views }

    /// Closes a view's page now, as freeing the view would. The name is
    /// outside the public framework, so it is asked first.
    @MainActor static func close(_ web: WKWebView) {
        let close = NSSelectorFromString("_close")
        if web.responds(to: close) { web.perform(close) }
    }

    /// How long a view a tab let go of may stay in memory before its page
    /// is closed by hand (#1806): time for WebKit's own answers to the
    /// view's last calls, which hold it, to come back.
    static let heldGrace: TimeInterval = 2

    /// Closes the page of a view nobody should be using any more, if
    /// something still holds the view after `delay` (#1806). The view is
    /// never shown again: a tab builds a new one when it wakes.
    @MainActor static func close(_ web: WKWebView, ifHeldFor delay: TimeInterval) {
        weak let held = web
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                if let held { close(held) }
            }
        }
    }

    /// Ends `web`'s page process if WebKit says it has stopped answering
    /// (its own responsiveness timer, the one behind Safari's "This webpage
    /// is not responding"). True if it was ended. Pages of the same site
    /// sharing that process were stuck with it, and come back as theirs is
    /// next shown (Browser.pageProcessEnded). `responsive` is for tests.
    @MainActor static var responsiveInTest: ((WKWebView) -> Bool)?
    @MainActor static func endIfHung(_ web: WKWebView, responsive: ((WKWebView) -> Bool)? = nil) -> Bool {
        let ask = "_webProcessIsResponsive", end = NSSelectorFromString("_killWebContentProcessAndResetState")
        guard web.responds(to: end), !closed(web) else { return false }
        let answering: Bool
        if let responsive {
            answering = responsive(web)
        } else {
            guard web.responds(to: NSSelectorFromString(ask)) else { return false }
            answering = web.value(forKey: ask) as? Bool ?? true
        }
        guard !answering else { return false }
        // Not _killWebContentProcess, which on macOS 27 leaves the process
        // running.
        web.perform(end)
        return true
    }

    /// Whether a view's page has been closed: it has no process any more.
    /// For the bench (Tests/closed_process.py).
    @MainActor static func closed(_ web: WKWebView) -> Bool {
        let key = "_webProcessIdentifier"
        guard web.responds(to: NSSelectorFromString(key)) else { return false }
        return (web.value(forKey: key) as? Int ?? 0) <= 0
    }

    /// WebKit's "developer extras": Inspect Element in a page's right-click
    /// menu, and the Web Inspector the View menu opens (see Inspector.swift).
    /// isInspectable alone only lets Safari's Develop menu reach the page.
    /// The name is outside the public framework, so it is asked first.
    /// A page the Web Inspector reaches, as every tab's is: Safari's Develop
    /// menu and Inspect Element both. The side panel's website follows the
    /// same rule through this.
    @MainActor static func inspectable(_ web: WKWebView) {
        if #available(macOS 13.3, *) { web.isInspectable = true }
        inspector(web.configuration.preferences)
    }

    /// Keep sites from seeing user-installed fonts. This also avoids
    /// missing canvas glyphs in WebKit's local font fallback (#2497).
    static func systemAndWebFonts(_ preferences: WKPreferences) {
        let set = NSSelectorFromString("_setShouldAllowUserInstalledFonts:")
        guard preferences.responds(to: set), let method = preferences.method(for: set) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method, to: Setter.self)(preferences, set, false)
    }

    static func inspector(_ preferences: WKPreferences, on: Bool = true) {
        let set = NSSelectorFromString("_setDeveloperExtrasEnabled:")
        guard preferences.responds(to: set) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(preferences.method(for: set), to: Setter.self)(preferences, set, on)
    }

    /// WebKit's ⌫ as Back and ⇧⌫ as Forward, off as in Safari (#1161).
    /// Back is ⌘[, or what Settings gives it. Settings › Keyboard & Mouse ›
    /// Backspace goes back turns it on (idea 1120): WebKit then goes back
    /// only for a ⌫ nothing in the page took — not in a field or editable
    /// text, not one the page stopped — with no ⌘, ⌥ or ⌃ held.
    static func backspaceStays(_ preferences: WKPreferences, settings: UserDefaults = Store.settings) {
        backspace(preferences, goesBack: settings.bool(forKey: Preferences.backspaceKey))
    }

    static func backspace(_ preferences: WKPreferences, goesBack: Bool) {
        let set = NSSelectorFromString("_setBackspaceKeyNavigationEnabled:")
        guard preferences.responds(to: set) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(preferences.method(for: set), to: Setter.self)(preferences, set, goesBack)
    }

    /// The switch turned: every page open now follows it, without a reload.
    /// A page's preferences are its configuration's, shared, and WebKit
    /// hands a change on to the page.
    @MainActor static func backspaceEverywhere() {
        for page in pages.allObjects { backspaceStays(page.configuration.preferences) }
    }

    /// Tab goes to every link on a page too, not only to fields and
    /// buttons: Safari's "Press Tab to highlight each item on a webpage",
    /// off there as here (#2107). ⌥Tab does the other one either way, which
    /// WebKit decides. Buttons and other controls also follow the Mac's own
    /// System Settings › Keyboard › Keyboard navigation, as in Safari.
    static func tabLinks(_ preferences: WKPreferences, settings: UserDefaults = Store.settings) {
        preferences.tabFocusesLinks = settings.bool(forKey: Preferences.tabLinksKey)
    }

    /// The switch turned: every page open now follows it, without a reload.
    @MainActor static func tabLinksEverywhere() {
        for page in pages.allObjects { tabLinks(page.configuration.preferences) }
    }
}
