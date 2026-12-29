import URLRules
import Combine
import ImageIO
import SwiftUI
import WebKit

// One web view per tab, kept alive for as long as the tab is. Switching tabs
// takes the old view out of the window and puts the new one in — the page does
// not reload, does not lose its scroll position, and does not forget what you
// typed into it. That is the whole trick behind switching feeling instant.
//
// Kept alive, that is, while it is worth what it costs. A tab nobody has
// looked at for half an hour gives its view back (see `sleep(picture:)`) and
// keeps what it takes to come back exactly where it was.

/// Kept off `Tab`, so a load redraws only the views that show it.
@MainActor
final class Navigation: ObservableObject {
    @Published fileprivate(set) var loading = false
    @Published fileprivate(set) var canGoBack = false
    @Published fileprivate(set) var canGoForward = false
}

@MainActor
final class Tab: ObservableObject, Identifiable, HandsKeysBack {
    private(set) var services: PageServices
    let id = UUID()

    /// The page. Built the first time anyone asks for it, not when the tab
    /// is — a session of twenty tabs coming back is twenty objects, not
    /// twenty web views and their processes fighting the first frame.
    var web: PageView {
        if let built { return built }
        let view = build()
        built = view
        return view
    }
    /// The web view if there is one yet, for the callers that must not be
    /// the reason there is.
    private(set) var built: PageView? {
        didSet { contentController = built?.configuration.userContentController }
    }
    /// The page's scripts and rules, kept from when it was built: a web
    /// view's `configuration` is a copy made afresh at every reading, which
    /// cost more than everything else done at a link followed.
    private(set) var contentController: WKUserContentController?
    /// How its page is to be made. A tab brought back from the last
    /// session has none until it is built: each configuration is a few
    /// WebKit objects (preferences, a content controller, the page's own
    /// preferences), and with hundreds of tabs that sleep all day they were
    /// most of what a tab cost. Only the store is decided at once, because
    /// it says where the tab's sign-ins are (see `store`).
    private var made: WKWebViewConfiguration?
    private var configuration: WKWebViewConfiguration {
        get {
            if let made { return made }
            let config = services.configuration(shy: shy, store: store)
            made = config
            return config
        }
        set {
            made = newValue
            store = newValue.websiteDataStore
        }
    }
    let extensionReturn = ExtensionReturnNavigation()

    /// A typed address may go into history alongside the page it redirects
    /// to, but only if it was this navigation that reached that page.
    var typedAddress: (url: URL, at: Date, navigation: WKNavigation?)?
    /// An address typed with no scheme that the field sent to https://
    /// (Address.url): tried over http:// once if https:// can't connect
    /// (HTTPSGuess, #2618). Cleared once used or replaced.
    var httpsGuess: URL?

    func finishTypedAddress(_ navigation: WKNavigation?) -> URL? {
        guard let navigation, let typedAddress, typedAddress.navigation === navigation else { return nil }
        self.typedAddress = nil
        return Date().timeIntervalSince(typedAddress.at) < 30 ? typedAddress.url : nil
    }

    /// Whether its page was made with the extension controller in it — every
    /// ordinary tab, and a private one only when extensions were allowed
    /// there as it was made (a controller can't be added to a page later).
    @available(macOS 15.4, *)
    @MainActor var extensionOwner: Extensions {
        if let owner = made?.webExtensionController?.delegate as? Extensions { return owner }
        let id = (delegate as? Browser)?.profileID ?? Profiles.profile(of: store)
            ?? store.identifier.map(Spaces.profile(of:)) ?? Profile.personalID
        return Extensions.of(id)
    }
    @available(macOS 15.4, *)
    var carriesExtensions: Bool { configuration.webExtensionController != nil }
    /// Where its cookies and sign-ins are kept.
    private(set) var store: WKWebsiteDataStore
    /// Whoever handles navigation and windows for this page; applied when
    /// the page is built, whenever that is.
    weak var delegate: (WKNavigationDelegate & WKUIDelegate)? {
        didSet {
            if let window = delegate as? Browser {
                if services !== window.pageServices {
                    services = window.pageServices
                    if let built {
                        built.attach(to: services)
                        followPullRequests()
                    }
                }
                passkeyRelay.bind(window.signIn.passkeys, page: built)
            }
            built?.navigationDelegate = delegate
            built?.uiDelegate = uiDelegate(delegate)
        }
    }
    /// An extension's page answers WebKit's question about recording the
    /// screen itself (see ExtensionCapture); held here, as WebKit doesn't.
    private var pageDelegate: NSObject?

    private func uiDelegate(_ delegate: (WKNavigationDelegate & WKUIDelegate)?) -> WKUIDelegate? {
        guard #available(macOS 15.4, *), let config = made, MainActor.assumeIsolated({ Extensions.ownsPages(config.userContentController) }) else { return delegate }
        let made = pageDelegate as? ExtensionPageDelegate ?? ExtensionPageDelegate()
        made.next = delegate
        pageDelegate = made
        return made
    }
    /// The stylesheet a page not yet built is to be armed with.
    private var veils = ""
    /// Private picks belong to this document, including when its tab moves windows.
    var passingVeils: [Veil] = []
    var passingCSS: String { passingVeils.map { "\n" + $0.rule }.joined() }

    @Paced private(set) var title = "" {
        didSet { if title != oldValue { TidyTitles.saw(self) } }
    }
    @Paced private(set) var address: URL? {
        didSet { if address != oldValue { clearPullRequestStatus() } }
    }
    @Published private(set) var pullRequestStatus: PullRequestStatus?
    private var pullRequestRead: UUID?
    private var pullRequestPreference: AnyCancellable?

    func clearPullRequestStatus() {
        if pullRequestRead != nil {
            pullRequestRead = nil
            built?.evaluateInSearch("window.__searchCancelPRRead?.()")
        }
        if pullRequestStatus != nil { pullRequestStatus = nil }
    }

    func readPullRequestStatus(enabled: Bool) {
        guard enabled, failure == nil, let view = built, let url = view.url,
              address == url, committed == url, let path = PullRequestStatus.path(for: url) else { return }
        clearPullRequestStatus()
        let read = UUID()
        pullRequestRead = read
        view.callInSearch(PullRequestStatus.inspect, arguments: [
            "address": url.absoluteString, "path": path,
        ]) { [weak self, weak view] value in
            // The URL alone isn't enough: Back, reload or off/on can bring
            // the very same address back while a result is on its way.
            guard let self, pullRequestRead == read else { return }
            pullRequestRead = nil
            guard let view, built === view, view.url == url, address == url, failure == nil,
                  let name = value as? String, let state = PullRequestStatus(rawValue: name) else { return }
            pullRequestStatus = state
        }
    }
    /// The address of the page that is actually on screen. `address` moves
    /// to where the tab is going as soon as a load starts, while the page
    /// and its certificate are still the old one's: what is said about the
    /// connection, and which passwords a sign-in box is offered, go by this
    /// one, set when the new page has arrived.
    @Paced private(set) var committed: URL?
    var printCancellations: PrintSheet.Cancellations?
    /// The view has drawn its first frame; until then the peek shows its
    /// skeleton (see PeekSkeleton). True from the start on a WebKit that
    /// doesn't say when.
    @Published private(set) var painted = false
    var pageAddress: URL? { committed ?? address }
    /// What the tab says at rest about where its page is (AtRest.swift):
    /// the document that arrived, never one only on its way. A page that
    /// opened this tab can write into it while the address it asked for is
    /// still loading, and that address must not vouch for what it wrote.
    /// A tab with no view (asleep, restored) has only its address to say.
    var restAddress: URL? {
        if failure != nil, let failedAt { return failedAt }
        return built == nil ? address : committed
    }

    /// Where the last load was going when it failed before arriving — a
    /// refused connection, a host that isn't there, a broken certificate —
    /// as WebKit's error names it (NSURLErrorFailingURLErrorKey), never as
    /// the page says it. WebKit puts its own address back to the page still
    /// underneath; the tab says, copies and reloads this one instead, as
    /// Safari and Chrome do (idea 1080): an OAuth code sent to a localhost
    /// port nothing listens on can be copied out. Only while the failure is
    /// up over the page: anything else that moves the tab lets it go.
    private(set) var failedAt: URL? {
        didSet { steps() }
    }

    /// The failure that `Browser.fail` has just put up was a load to `url`.
    func failed(at url: URL?) {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        failedAt = url
        address = url
    }

    private(set) var documentGeneration: UInt64 = 0

    func didCommit() {
        documentGeneration &+= 1
        needsTopColor = true
        // The last page's colour stays until this one's is read: from one
        // dark page to the next, the row went white in between (#2729).
        passingVeils = []
        codeFieldID = nil
        built?.clearMessageCodeHint()
        built?.stopSmartZoom()
        clearPullRequestStatus()
        built?.invalidateNavigationMode()
        lastHeard = nil
        built?.draftFrames.removeAll()
        popupGesture.clear()
        // A woken page has its sessionStorage and its place back; later
        // ones don't get them.
        let session = KeptSession.committed(self), place = KeptPlace.committed(self)
        if session || place { arm(hiding: veils) }
        // What the old page was refused went with it.
        if !blockedPopups.isEmpty { blockedPopups = [] }
        // A translated page is gone; its frames with it.
        if translator != nil || translation != nil || !translateFrames.isEmpty { translationGone(sleeping: false) }
        // A new document: whatever the old one waited for under its field
        // went with it.
        if let built { passkeyRelay.forget(built) }
        // What was paused from the tab went with the old page's tracks, and
        // what it waited for with the old page.
        dropWaiting()
        cameraPaused = false
        microphonePaused = false
        // Its videos too: the new one says when one of its own plays.
        playingVideo = false
        // about:blank too: a document another page wrote into (an opener
        // sending its window there, then writing) is that page's, not the
        // one before it, and is offered nothing that belonged to it.
        if let built {
            if let url = built.url { committed = url }
            PrintSheet.didCommit(self)
            let site = SiteStyles.host(of: built.url)
            SiteFonts.hand(services.web.styles.css(on: site), of: site, to: built)
            DevToolsPackages.documentChanged(built)
        }
        // A link followed out of an article is a page, not an article: ⇧⌘R
        // reads it rather than reloading it, and the article's corner goes.
        reader = false
        // Whatever failed before it, this page is the one on screen now.
        if failedAt != nil {
            failedAt = nil
            if let url = built?.url, url.absoluteString != "about:blank" { address = url }
        }
        // A page arrived after all: the address is its own again.
        if held != nil, let url = built?.url, url.absoluteString != "about:blank" {
            held = nil
            address = url
        }
    }

    /// An address the tab shows, and reports to extensions, without loading
    /// it (see ExtensionAuth.handOver). The page on screen stays. WebKit
    /// going back to that page's address as the cancelled load unwinds is not
    /// a move, so the observer below lets it pass. The page is WebKit's own
    /// current item, not `committed`, which a same-site load in progress has
    /// already moved on.
    private(set) var held: URL?
    private var heldOver: URL?

    func hold(_ url: URL) {
        held = url
        heldOver = built?.backForwardList.currentItem?.url
        address = url
        failure = nil
    }
    /// Views read these from `nav`: read through the tab, a view isn't redrawn when they change.
    let nav = Navigation()
    private(set) var loading: Bool {
        get { nav.loading }
        set { if nav.loading != newValue { nav.loading = newValue } }
    }
    private(set) var canGoBack: Bool {
        get { nav.canGoBack }
        set { if nav.canGoBack != newValue { nav.canGoBack = newValue } }
    }
    private(set) var canGoForward: Bool {
        get { nav.canGoForward }
        set { if nav.canGoForward != newValue { nav.canGoForward = newValue } }
    }
    /// Set when the page never arrived — no host, no network, a refused
    /// connection, a process that kept dying. Shown in place of the page
    /// rather than in a dialog.
    @Published var failure: String? {
        didSet {
            if failure == nil {
                dead = false
                if failedAt != nil { failedAt = nil }
                // A page came, or the tab went elsewhere: no more tries.
                if dnsRetryMade { dnsRetry.stop() }
            } else {
                clearPullRequestStatus()
            }
        }
    }
    /// Tries at a page that failed on its lookup (DNSRetry.swift).
    private(set) lazy var dnsRetry: DNSRetry = {
        dnsRetryMade = true
        return DNSRetry(tab: self)
    }()
    private var dnsRetryMade = false
    /// How far down the page you are, nought to one. The tab's own pill fills
    /// with it. Kept apart from the rest of the tab (see Reading): it changes
    /// all the way down a page, and only the fill has any use for it.
    let meter = Reading()
    /// How long the page is, in screens of it: one for a page that doesn't
    /// scroll. Read with the meter, from the same report; nothing is drawn
    /// from it as it changes (see TabSwitcher's moons). None before the page
    /// has said.
    private(set) var screens: Double?
    var reading: Double {
        get { meter.value }
        set { if meter.value != newValue { meter.value = newValue } }
    }

    /// True while the page has been stripped back to its article.
    @Published private(set) var reader = false

    /// Asking the site for its markdown, which can take a moment; a second
    /// ⇧⌘R meanwhile is the same request, not another.
    private var seekingTwin = false

    /// Leaving reading mode reloads rather than putting the old markup back:
    /// restoring the HTML gives you a page that looks right and does nothing,
    /// because every listener the page had was thrown away with it.
    func toggleReader(_ done: @escaping (Bool) -> Void) {
        guard isWeb else {
            done(false)
            return
        }
        guard !reader else {
            reader = false
            web.reload()
            done(true)
            return
        }
        guard !seekingTwin else { return }
        guard services.prefs.readsTwins else {
            guess(done)
            return
        }
        seekingTwin = true
        let view = web
        let token = loadGeneration
        let page = view.url
        view.callAsyncJavaScript(Reader.twin, arguments: [:], in: nil, in: Web.world) { [weak self, weak view] result in
            guard let self, let view, self.loadGeneration == token, self.built === view, self.seekingTwin else { return }
            self.seekingTwin = false
            // Gone somewhere else while the twin was on its way: it belongs
            // to a page that isn't there any more, and so does the guess.
            guard view.url == page else { return }
            guard let found = try? result.get() as? [String: Any],
                  let text = found["text"] as? String,
                  let address = (found["url"] as? String).flatMap(URL.init(string:)) else {
                self.guess(done)
                return
            }
            let twin = Markdown.page(text, base: address)
            guard !twin.html.isEmpty else {
                self.guess(done)
                return
            }
            let from = (found["from"] as? String).map { $0.isEmpty ? "markdown" : "\($0) · markdown" } ?? "markdown"
            let arguments: [String: Any] = [
                "html": twin.html,
                "title": twin.title ?? found["title"] as? String ?? "",
                "from": from,
                "sheet": Reader.sheet,
                "readerLook": Reader.look.rawValue,
            ]
            view.callAsyncJavaScript(Reader.show, arguments: arguments, in: nil, in: Web.world) { [weak self] result in
                let worked = (try? result.get()) as? String == "read"
                if worked { self?.reader = true }
                done(worked)
            }
        }
    }

    /// The page's own article, worked out from the page (see Reader.script).
    private func guess(_ done: @escaping (Bool) -> Void) {
        let arguments: [String: Any] = ["sheet": Reader.sheet, "readerLook": Reader.look.rawValue]
        web.callAsyncJavaScript(Reader.script, arguments: arguments, in: nil, in: .page) { [weak self] result in
            let worked = (try? result.get()) as? String == "read"
            if worked { self?.reader = true }
            done(worked)
        }
    }

    /// The site's icon, for tabs set to wear one. From the cache the moment
    /// the tab has an address, and from the page a moment after it loads.
    @Paced var icon: NSImage?
    /// The page's own colour: its background, else its theme-color. The
    /// address row takes it with Show only the site, as Arc's does
    /// (PageTint, Toolbar.swift).
    @Published private(set) var pageColor: NSColor?

    /// The letter a pinned tab is reduced to, and what a tab shows in place of
    /// an icon it doesn't have yet.
    var monogram: String {
        if let page { return String(page.title.prefix(1)) }
        // A file on this Mac has no host: its name's first letter.
        if let address, address.isFileURL {
            let name = address.lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "/."))
            return name.first.map { String($0).uppercased() } ?? "•"
        }
        let host = address?.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
        return host.first.map { String($0).uppercased() } ?? "•"
    }

    func adoptIcon() {
        // Its own page's, while it is on that page: not the one another tab
        // of the site just drew.
        if page == nil, keepsLiveIcon() { return }
        // Set only when it is another picture: each setting draws this tab's
        // row again, and an icon arriving for a site sets it on every tab of
        // that site in every window.
        let new = page.map(\.glyph) ?? services.web.icons.cached(for: address, shy: shy)
        if icon !== new { icon = new }
    }

    /// The icon this tab's own page changed to after loading, and the site
    /// and page it was drawn on. Gmail draws its unread count into its icon,
    /// and every profile's Gmail is the same address: the count is this
    /// tab's account's, not the site's, and kept for the site it went on
    /// every profile's pin (#2211); a tab's number drawn by an extension
    /// went on its neighbours' the same way (#1533).
    var liveIcon: (site: String, page: String, image: NSImage)?

    /// Whether the tab is still on the page its live icon was drawn on, and
    /// so wears it; one gone to another page lets it go.
    @discardableResult
    func keepsLiveIcon() -> Bool {
        guard let live = liveIcon, let address, Favicons.site(address) == live.site, Favicons.page(address) == live.page else {
            liveIcon = nil
            return false
        }
        if icon !== live.image { icon = live.image }
        return true
    }

    /// True while the caret is in something on the page that takes typing.
    @Published var typing = false
    /// True while the page has taken over the screen: from the moment
    /// WebKit has the page in its own full-screen window until it starts
    /// giving it back (see the fullscreenState watch in `build`), so the
    /// window's chrome steps aside and comes back while that window covers
    /// ours, and the page comes home once, at its own size.
    @Published var immersed = false {
        didSet { if immersed != oldValue { immersion.send(immersed) } }
    }
    /// `immersed`, once it has changed: $immersed speaks before the value
    /// is set, and what the window works out from it has to see the new one.
    let immersion = PassthroughSubject<Bool, Never>()

    /// True while this tab's page is out in the little window.
    @Published var floating = false {
        // Back in its tab, paused: the media keys go back as after any pause.
        didSet { if oldValue, !floating { rearmQuiet() } }
    }
    /// True while WebKit reports a video of this tab is out in macOS's native
    /// picture in picture (`_webView:hasVideoInPictureInPictureDidChange:`).
    @Published private(set) var inPictureInPicture = false
    /// Grace timer while `webkitSetPresentationMode('picture-in-picture')`
    /// settles asynchronously into WebKit's delegate callback.
    private var pictureInPictureGrace: DispatchWorkItem?
    /// True while window occlusion detection was turned off by us (see
    /// settleAwake), so it is restored only when we changed it.
    private var pausedOcclusion = false
    /// Whether the page is using the camera, the microphone or the screen
    /// (StageView.onCall), kept current by `callWatch`.
    @Published private(set) var onCall = false
    /// The camera and the microphone the page holds, each live, paused or
    /// not in use: what the tab's marks show (CaptureSign), kept current by
    /// `callWatch` with `onCall`.
    @Published private(set) var capture = Capture()
    private var callWatch: CallWatch?

    struct Capture: Equatable {
        var camera: WKMediaCaptureState = .none
        var microphone: WKMediaCaptureState = .none
        var any: Bool { camera != .none || microphone != .none }
    }

    /// The camera paused, or live again: the page keeps it, its picture
    /// black meanwhile, as a call's own camera button does. Only a camera
    /// the tab shows.
    ///
    /// A pause holds until it is undone from the tab: the page asking for
    /// the camera or the microphone again waits meanwhile (holdWhilePaused),
    /// and never has a live frame or sound. It goes with the document, as
    /// the page's tracks do.
    func pauseCamera(_ paused: Bool) {
        guard let built, built.cameraCaptureState != .none || capture.camera != .none else { return }
        cameraPaused = paused
        if built.cameraCaptureState != .none { built.setCameraCaptureState(paused ? .muted : .active) {} }
        if !paused { resumed() }
    }

    /// The microphone paused, or live again, the same way.
    func pauseMicrophone(_ paused: Bool) {
        guard let built, built.microphoneCaptureState != .none || capture.microphone != .none else { return }
        microphonePaused = paused
        if built.microphoneCaptureState != .none { built.setMicrophoneCaptureState(paused ? .muted : .active) {} }
        if !paused { resumed() }
    }

    /// Paused from the tab, and not resumed there yet.
    private var cameraPaused = false
    private var microphonePaused = false
    /// What the page asked for meanwhile: asked again once nothing is
    /// paused, or refused when the page goes.
    private var waiting: [(again: () -> Void, drop: () -> Void)] = []

    /// The page asking for the camera or the microphone (the same again, or
    /// either after stopping what it had) while either is paused from the
    /// tab: held until both are resumed there. WebKit's yes makes every
    /// device of the page live again at once, the paused ones included, so
    /// muting them after would let the page have them live meanwhile.
    func holdWhilePaused(again: @escaping () -> Void, drop: @escaping () -> Void) -> Bool {
        guard cameraPaused || microphonePaused else { return false }
        waiting.append((again, drop))
        showCapture()
        return true
    }

    private func resumed() {
        if !cameraPaused, !microphonePaused, !waiting.isEmpty {
            let asked = waiting
            waiting = []
            asked.forEach { $0.again() }
        }
        showCapture()
    }

    private func dropWaiting() {
        let asked = waiting
        waiting = []
        asked.forEach { $0.drop() }
    }

    private func showCapture() {
        guard let built else { return }
        let held = keepPaused(built)
        if capture != held { capture = held }
    }

    /// The marks: WebKit's states, with what is paused from the tab kept
    /// paused. A paused device live again by some other way is muted again
    /// at once; one the page waits for shows paused, to be resumed.
    private func keepPaused(_ web: WKWebView) -> Capture {
        var held = Capture(camera: web.cameraCaptureState, microphone: web.microphoneCaptureState)
        if cameraPaused, held.camera == .active {
            web.setCameraCaptureState(.muted) {}
            held.camera = .muted
        }
        if microphonePaused, held.microphone == .active {
            web.setMicrophoneCaptureState(.muted) {}
            held.microphone = .muted
        }
        if !waiting.isEmpty {
            if cameraPaused, held.camera == .none { held.camera = .muted }
            if microphonePaused, held.microphone == .none { held.microphone = .muted }
        }
        return held
    }

    /// A sideways swipe in progress, for the disc that shows it. Kept apart
    /// from the rest of the tab, as the meter is: it changes with every event
    /// of the swipe, and only the disc has any use for it.
    let pulling = Pulling()
    var pull: Pull? {
        get { pulling.pull }
        set { pulling.pull = newValue }
    }

    /// What going back from the first page does, for a tab where it does
    /// anything (see PageView.leave).
    var leave: (() -> Void)? {
        didSet { built?.leave = leave }
    }

    /// What a site opens at until you zoom it yourself: Settings › General ›
    /// Page zoom. Read from the file, not from the one object the window holds.
    var defaultZoom: CGFloat {
        CGFloat(services.settings.object(forKey: "pageZoom") as? Double ?? 1)
    }

    /// Remembered for the site, not for the tab: setting a paper's type to
    /// 125% once should be the last time you think about it. A site at the
    /// size every site starts at keeps nothing, and follows that size.
    func rememberZoom() {
        guard let host = address?.host(), !shy else { return }
        if abs(zoom - defaultZoom) < 0.01 {
            services.settings.removeObject(forKey: "zoom." + host)
        } else {
            services.settings.set(Double(zoom), forKey: "zoom." + host)
        }
    }

    func applyRememberedZoom() {
        guard let host = address?.host() else { return }
        let kept = (services.settings.object(forKey: "zoom." + host) as? Double).map { CGFloat($0) }
            ?? defaultZoom
        guard abs(kept - web.pageZoom) > 0.004 else { return }
        web.pageZoom = kept
        zoom = kept
    }

    /// How much bigger the page is being drawn. Not a magnifying glass over
    /// the rendered page — the page is laid out again at this size, so text
    /// stays as sharp at 200% as it was at 100%.
    @Published private(set) var zoom: CGFloat = 1

    var onZoom: ((Tab, CGFloat) -> Void)?
    /// The resolved address under the pointer, or nil when it leaves a link.
    var onLink: ((Tab, String?) -> Void)?
    /// The page took the keys (see PageView.onKeys).
    var onKeys: ((Tab) -> Void)?

    /// True while something on the page is making noise, so the row can say
    /// which tab it is coming from.
    @Published var noisy = false
    /// When this page's sound last stopped, or last started: a player left
    /// paused in the middle of a track waits longer to sleep (#1906, see
    /// Browser.leftLongEnough). Dropped with the document.
    var lastHeard: Date?
    /// A video of the page's own document is playing, as the page last
    /// said (see MediaKeys.watch). Sound or none: a muted one counts.
    var playingVideo = false
    /// Paused from the player at the foot of the sidebar, to be played again
    /// from there (see Player.swift).
    @Published var stilled = false
    /// WebKit's media suspension, put on by the player's pause for what a
    /// script can't reach, and lifted by its play or `handPause` (Player.swift).
    private var suspended = false
    /// Darkened by Search, as its page last said (see Dusk.swift).
    @Published var dusked = false
    /// What the page measured: true, dark by itself; nil, not yet measured.
    var duskNative: Bool?
    /// The page's frames that asked whether it is darkened, to be told
    /// when that changes. Let go of with the page (see Browser's
    /// decidePolicyFor).
    var duskFrames: [WKFrameInfo] = []
    /// Silenced by hand from its speaker or its menu: the page plays on and
    /// is not heard. WebKit keeps the mute on the view from one page to the
    /// next, so it is set on a view built new before that view begins loading
    /// the tab's page (see build()).
    @Published var muted = false
    /// An extension is recording from this tab's page (see RecordingIndicator).
    @Published var recording = false
    /// A coding agent is working in this tab now (AgentControl): a dot on
    /// its icon's corner, gone once it moves on, goes idle or disconnects.
    @Published var agentWorking = false

    /// Not `web`: a tab asleep is muted without being woken, and hears of
    /// it when its page is built again.
    func toggleMute() {
        muted.toggle()
        if let built { Muter.set(muted, on: built) }
    }

    /// What the page hands back when you point at something and click it.
    var onPick: ((Tab, Veil) -> Void)?
    /// What the page hands back when you drag it instead: moved or resized.
    var onShape: ((Tab, Veil) -> Void)?
    /// The page has a sign-in on it; the page has just sent one.
    var onSignIn: ((Tab) -> Void)?
    /// The caret has entered or left one of the sign-in boxes; where the box
    /// is, in the web view's points, or nil when it has left. Then whether
    /// it goes with a password, and whether it is a first step's name box,
    /// which takes the name alone.
    /// Then whether it is a box for a verification code.
    /// Last, what else the box takes that Search can fill (Fill), if not a
    /// sign-in.
    var onField: ((Tab, CGRect?, Bool, Bool, Bool, Bool, Fill?) -> Void)?
    /// What is typed in the sign-in name box the caret is in, as the page
    /// last said: the list under it keeps the accounts whose name starts
    /// with it. Empty in any other box. In memory only.
    private(set) var fieldTyped = ""
    var codeFieldID: String?
    var onCodeFocus: ((Tab, WKFrameInfo, String?) -> Void)?
    /// A box that takes something other than a sign-in.
    enum Fill: Equatable {
        case generate(String, needsAccount: Bool)
        /// A detail on your own card in Contacts (MeCard): its kind, as
        /// autocomplete names it ("email", "postal-code"…), and the page's
        /// number for the box, which a pick has to find the caret still in.
        case contact(String, box: Int)
        /// A payment card's box (CardRelay.core): its kind ("cc-number",
        /// "cc-exp"…) and the page's number for it.
        case card(String, box: Int)
    }
    /// The login and its HTTPS origin for Apple Passwords, taken before the
    /// form can take the tab to a different page.
    /// Then whether it may only update an account, and whether Apple
    /// Passwords should ask for the name rather than use the login's.
    var onCredentials: ((Tab, Login, String?, Bool, Bool) -> Void)?
    var onPickEnd: ((Tab) -> Void)?
    var onPickTrouble: ((Tab, String) -> Void)?
    /// Right-click landed on an image. WebKit's own menu offers to copy or
    /// download it and then, on at least some sites, does neither — see
    /// ImageMenu.swift for why this is built rather than patched.
    var onImageMenu: ((Tab, URL) -> Void)?
    /// WebKit's Copy Image (true) or Download Image (false) chosen over a
    /// picture that is also a link, done as the image menu does them.
    var onImageItem: ((Tab, URL, Bool) -> Void)?
    /// The picture menu's items, in place of WebKit's menu over a picture
    /// that is no link (PictureMenu).
    var onPictureItems: ((Tab, URL) -> [NSMenuItem])?
    /// Where the last image right-clicked came from (see ImageMenu.swift).
    var imageFrame: WKFrameInfo? { images.frame }
    var searchName: (() -> String?)?
    var onSearch: ((Tab, String) -> Void)?
    /// Go to a selected address, from the page's right-click menu.
    var onGoTo: ((Tab, URL) -> Void)?
    /// ⌘+two-finger swipe on the page: opens the previous/next history page
    /// in a new tab without leaving this one (#1924).
    var onOpenHistory: ((Tab, URL, Bool) -> Void)?
    /// Bookmark This Page in the page's right-click menu (Browser.bookmark),
    /// and whether the page is kept already, for its title.
    var onBookmark: ((Tab) -> Void)?
    var groundTitle: ((Tab) -> String?)?
    var onGround: ((Tab) -> Void)?
    var isKept: ((Tab) -> Bool)?
    /// "Add to Search" was pressed on the Chrome Web Store page this tab shows.
    var onStoreAdd: ((Tab) -> Void)?
    /// Only ⌘-click can start a group, though the middle button opens a
    /// tab behind the page too (see MiddleRelay).
    enum LinkClick { case middle, command, shiftCommand }
    var onLinkClick: ((Tab, URL, LinkClick) -> Void)?
    /// A page on this Mac's link to another file, clicked: here, or in a
    /// tab of its own for target="_blank" (see MiddleRelay).
    var onFileLink: ((Tab, URL, Bool) -> Void)?
    /// Sent where this tab's view can't go: from an extension's page to the
    /// web or another extension, or from the web to an extension's page.
    /// WebKit keeps each kind of view to its own pages, so the tab has to be
    /// swapped for one built for the address (see Browser.replace).
    var onCross: ((Tab, URL) -> Void)?
    /// The extension whose store page has its own "Add to Search" button in
    /// place — so the bar at the bottom of the window doesn't offer it twice.
    @Published var storePlaced: String?

    private let relay = ScrollRelay()
    private let veils_ = VeilRelay()
    private let forms = FormRelay()
    private let cardRelay = CardRelay()
    private let images = ImageRelay()
    private let selections = SelectionRelay()
    private let media = MediaKeys()
    var mediaFrames: [WKFrameInfo] { media.frames }
    /// Counting down once the page's sound stops, to give the media keys
    /// back (see MediaKeys.swift). One at most.
    private var quiet: Timer?
    /// For the bench.
    var hushing: Bool { quiet != nil }
    private let shop = StoreRelay()
    private let iconChanges = IconRelay()
    private let middles = MiddleRelay()
    private let dusk = DuskRelay()
    private let meetPiP = MeetPiPRelay()
    /// Google Meet's own little window (MeetPiP.swift): the page gave
    /// mediaSession the handler Chrome calls on a tab switch; it asked for
    /// its window just now; and when Search's tab switch asked for one.
    var meetPiPArmed = false
    var meetPiPAsk: (at: TimeInterval, width: Double, height: Double)?
    var meetPiPAuto: TimeInterval?
    var popupGesture = PopupGesture()
    /// Windows this page asked for and was refused, newest last, a few at
    /// most: the quiet sign beside its title offers them (BlockedPopups.swift).
    /// Gone with the page.
    @Published var blockedPopups: [BlockedPopup] = []
    /// A private tab's own Always Allow: only for as long as the tab, never
    /// written anywhere, as its Keep This Site Awake.
    var popupSites: Set<String> = []
    /// A private tab's own Always allow to open an app (AppSites.swift):
    /// only for as long as the tab, never written anywhere.
    var appSites: [String: Set<String>] = [:]
    /// Translate Page (Translate.swift): what the sign beside the title
    /// shows, the run while there is one, the frames that said they're
    /// there, a private tab's own Always Translate, and the page a tab put
    /// to sleep translated was on. All in memory, gone with the tab.
    @Published var translation: TranslationMark?
    var translator: PageTranslator?
    var translateFrames: [WKFrameInfo] = []
    var translateLanguages: Set<String> = []
    var translateOnWake: (url: URL, to: String)?
    private let translateRelay = TranslateRelay()
    private let passkeyRelay = PasskeyRelay(standalone: { AppDependencies.pagePasskeys })
    private let hovered = HoveredLink()
    private let ears = AudioWatch()
    /// Its hidden page's timers kept at full pace while it plays (fullPace).
    private(set) var pacing = false

    // Private exceptions belong only to this tab, never its session record.
    @Published var awakeSites: Set<String> = []

    var awakeHost: String? {
        guard let address, ["http", "https"].contains(address.scheme?.lowercased()) else { return nil }
        return address.host()?.lowercased()
    }

    /// A tab that keeps nothing: its own cookies, no history, no place in the
    /// session. Signed in as nobody, and forgotten when it goes.
    let shy: Bool

    /// The account last filled here from Apple's Passwords app, so sending
    /// it isn't offered a second place in Search's keychain. A keyed hash of
    /// the password, never the password.
    var appleFill: AppleFill?

    /// A tab a script opened through the bench, beside yours. Signed in as
    /// you, so it sees what you see — but never selected for you, never in
    /// the session or the history, and gone when the script is done.
    let bench: Bool

    /// A bench tab a coding agent opened (AgentControl): marked as its own
    /// in the row, and kept to the web.
    var agent = false

    /// The tab whose page opened this one, when a script did. Sign-in flows
    /// hand you back to it when they are done.
    var opener: Tab.ID?

    /// Opened for a link, from another app or a ⌘-click, rather than by you:
    /// a tab that may be left over once its page sends you on to an app
    /// (LeftoverTabs.swift). A tab with an opener is one too.
    var forLink = false

    /// A window a page opened at a size of its own, or without a toolbar:
    /// a pop-up, not a link. It is named by its site, never by its title — a
    /// page that opens one can call it anything, "Sign in with Google" over
    /// somebody else's address included.
    var popup = false

    /// One letter, when the tab has been pinned. A pinned tab keeps its place
    /// at the head of the row and gives up its title for that letter — which
    /// is all you need for the five or six pages you keep open all day.
    @Published var pin: String? {
        didSet {
            if pin == nil, oldValue != nil { letGo = Date() }
            if (pin == nil) != (oldValue == nil) { indexedIn?.invalidate() }
        }
    }
    /// Pinned by an extension (chrome.tabs.create or tabs.update with
    /// pinned: true), not by you: Coupert opens its affiliate redirect that
    /// way on every checkout page, and each one became a pin, written to
    /// pins.json, synced and back at every launch (idea 1462). It is an
    /// ordinary tab at the top of the row instead, which reads back pinned
    /// to extensions (ExtensionTab.isPinned) for as long as it is open. Kept
    /// in memory only: the session doesn't write it.
    @Published var extensionPinned = false
    /// The token carries no reference to a browser, a tab or a web view.
    /// Replacing it invalidates the old row even when a tab changes windows.
    var indexedIn: TabRowIndex.Membership? {
        willSet { if indexedIn !== newValue { indexedIn?.invalidate() } }
    }
    /// For a pin, the page it was pinned at: a double-click on it goes back
    /// there (Browser.goHome). Said when it moves, and only then: a pinned
    /// row draws itself by it (PinIconHome), and Replace Pinned Page with
    /// Current URL, in this window or another, changes nothing else the
    /// row watches.
    var home: URL? {
        willSet { if newValue != home { objectWillChange.send() } }
    }
    /// For a pin, which of the pins it is, in every window (see Pins.swift).
    var pinID: UUID?
    /// For a pin, the title it is kept with in pins.json (PinDef.title), and
    /// what its row says at rest on its pinned page: the page's title when
    /// it was pinned, or the name a pin renamed in Arc or Zen was brought in
    /// with. Never the title of wherever the pin wandered since: written
    /// from that, a name brought in was lost the first time the pin was
    /// browsed in, and ⌘W with Pins go back home left the host in its
    /// place, the row saying 127.0.0.1 or mail.google.com (idea 937).
    var pinTitle: String?
    /// For a pin, one every space shows (see Pins.shared). Set when the row
    /// is built; pins.json, not the session, says which pins these are.
    var everywhere = false
    /// For a pin, the site a link from it was just peeked at, and when: the
    /// page's own script sending the pin there after all is turned away
    /// (see Browser.peek).
    var peeked: (site: String, at: Date)?
    /// For a pin, kept as a row under the squares rather than as a square:
    /// Arc's pinned list, below its favourites. Still a pin in every other
    /// way: put down by ⌘W, the same in every window, never in a group.
    /// Drawn as a square while Settings › Tabs › Pinned rows is off, or
    /// with the tabs across the top.
    @Published var listed = false {
        didSet { if listed != oldValue { indexedIn?.invalidate() } }
    }
    /// For a pinned row, the folder among the rows that holds it (see
    /// PinFolders.swift). Set when the row is built, from pins.json.
    var pinFolder: UUID?

    /// For an open tab that isn't a pin, which of the open tabs it is, in
    /// every window, while Settings › Tabs › Same tabs in every window is on
    /// (see Twins.swift). Each window holds its own tab for it, as for a pin.
    var twinID: UUID?

    /// The group that holds this ordinary tab in the sidebar.
    @Published var groupID: UUID? {
        didSet {
            if groupID == nil, oldValue != nil { letGo = Date() }
            if groupID != oldValue { indexedIn?.invalidate() }
        }
    }

    /// A name you gave it, in place of whatever the page calls itself. It
    /// stays through navigation: a tab you named is a tab you are keeping for
    /// a job, not for a page.
    ///
    /// Pinned, grouped and named are the three ways of keeping a tab when
    /// tabs close themselves (see Closing.swift). A tab let go from any of
    /// them starts its time from then (letGo), not from whenever it was
    /// last left.
    @Published var name: String? {
        didSet {
            guard name == nil, oldValue != nil else { return }
            letGo = Date()
            TidyTitles.saw(self)
        }
    }

    struct Tidied: Equatable {
        let of: String
        let text: String
        let quiet: Bool
    }
    @Published var tidy: Tidied?

    var worn: String? {
        guard let tidy, services.prefs.tidiesTitles, tidy.of == TidyTitles.plain(title) else { return nil }
        return tidy.text
    }

    var glint: String? {
        tidy?.quiet == true ? nil : worn
    }

    /// When you last looked at it. The summon lists pages by this, because
    /// what you were just reading is what you are most likely to want back.
    /// Written into the session, so a tab's time away counts across quits.
    private(set) var touched = Date()
    /// What the window it is in listens to in it (Browser.prepare): it goes
    /// with the tab.
    var subscriptions = Set<AnyCancellable>()
    /// Whether `touched` says a look at all: a tab made this run and never
    /// looked at has only the time it was made there (see FolderPeek).
    private(set) var looked = false
    /// When it was last let go of: unpinned, taken out of its group, its
    /// name taken away. Kept apart from `touched`, which says when you last
    /// looked, for ⌃Tab and for where ⌘W on a pin lands; letting go of a
    /// tab isn't looking at it. In the session too (see Closing.swift).
    var letGo: Date?
    /// Since when a tab that closes itself counts as left: the later of the
    /// last look and the last letting go.
    var leftSince: Date { max(touched, letGo ?? .distantPast) }

    /// What was typed into this blank tab's field and not sent, kept while
    /// another tab is in front: the field is one for every tab. Only ever in
    /// memory, and gone once the tab goes somewhere or closes.
    var draft = ""

    /// The field left by closing the last page needs a tab to take the
    /// address, but in floating mode it has no tile of its own (#2625).
    var leftByLastClose = false

    var isFloatingPlaceholder: Bool {
        leftByLastClose && services.prefs.floatingNewTab && isBlank && pending == nil
            && draft.isEmpty && pin == nil && groupID == nil && name == nil && !shy && !bench
    }

    /// Set on a tab brought back from the last session and not yet opened. It
    /// has a name and an address in the row, and costs nothing until you go to
    /// it — which is the difference between a browser that starts in half a
    /// second with twenty tabs and one that doesn't.
    private(set) var pending: URL? {
        didSet {
            if pending == nil, oldValue != nil { TidyTitles.saw(self) }
            if pending == nil {
                restored = false
                tucked = false
            }
            if pending == nil, oldValue != nil { keptInViewChanged() }
            if pending == nil, sleepConfirmation != nil { sleepConfirmation = nil }
        }
    }

    /// Holding no page only because it hasn't been opened since it came
    /// back (from the last session, or reopened): not let go of, as a tab
    /// put down with ⌘W or put to sleep is.
    private(set) var restored = false

    /// Put down with ⌘W (`rest`) and not opened since: told apart from a
    /// tab the browser put to sleep, which `sleep(picture:)` leaves asleep
    /// just the same. In memory only, as `restored` is (#1603). Mostly
    /// asleep too; on one of Search's own pages, which has no page to let
    /// go of, it is the only sign of the ⌘W.
    private(set) var tucked = false

    /// Kept in view under its folded folder, with Settings › Spaces & Pins ›
    /// Open pins stay under a folded folder on (Browser.pinRowLines): open,
    /// or put to sleep by the browser, by the clock or by hand. Not one
    /// waiting since launch, nor one closed with ⌘W: only that tucks it
    /// back in (#1603).
    var keptInView: Bool { Tab.keptInView(asleep: asleep, restored: restored, tucked: tucked) }

    nonisolated static func keptInView(asleep: Bool, restored: Bool, tucked: Bool) -> Bool {
        !tucked && !(asleep && restored)
    }

    /// The column works a folded folder's lines out from the browser: a
    /// pin woken, or closed with ⌘W, says so, and only while that switch
    /// is on.
    private func keptInViewChanged() {
        guard pin != nil, services.prefs.folderKeepsOpen else { return }
        (delegate as? Browser)?.objectWillChange.send()
    }

    /// Shown faded, as a tab holding no page is: not a pin that is only
    /// waiting to be opened since launch. Pins stay awake, and one that was
    /// never let go looked asleep (faded with Dim sleeping tabs on, and its
    /// square too) until first opened; a pin put down with ⌘W, put to sleep
    /// by hand, or let go in another space or with every window closed still
    /// looks it.
    /// Settings › Tabs › Dim pins not opened since launch, off unless
    /// chosen, has those look it too (#2140).
    var looksAsleep: Bool { Tab.looksAsleep(asleep: asleep, pinned: pin != nil, restored: restored, dimsWaitingPins: services.prefs.dimsWaitingPins) }

    nonisolated static func looksAsleep(asleep: Bool, pinned: Bool, restored: Bool, dimsWaitingPins: Bool) -> Bool {
        asleep && (dimsWaitingPins || !(pinned && restored))
    }

    /// For a tab put to sleep for not being looked at: the page's own history
    /// — the back list, the page, where it was scrolled to — handed to the
    /// view built to wake it, so it opens exactly where this one was left.
    private var memory: Any?

    /// The same, for a tab about to close: what ⇧⌘T hands back, so the tab
    /// comes back with Back and Forward and its place on the page, not as
    /// its address typed in again (see Browser.Ghost). Nothing while a page
    /// is still arriving, as `rehome` has it: the state then still holds the
    /// page being left, and the tab would come back there.
    var keepsake: Any? {
        guard let built else { return memory }
        return built.isLoading ? nil : built.interactionState
    }
    /// The last picture of that page, compressed, for the moment it wakes:
    /// kept in a file, so the hundreds a long run leaves cost the app none of
    /// its memory (see KeptPicture).
    private var picture: KeptPicture?
    /// The waking page needs these even if a different window puts its tabs to sleep.
    var sleepingSession: String?
    var sleepingPlace: String?
    /// The switcher can check a cached thumbnail without reading the
    /// full-size picture from disk on the main thread.
    var hasKeptPicture: Bool { picture != nil }
    /// For the bench.
    var keptPicture: Data? { picture?.bytes }
    /// That picture, over the stage while the page is rebuilt underneath it:
    /// coming back to a tab that slept starts from what you left, not white.
    @Published private(set) var cover: NSImage?
    /// Its page went to another window, picked there (Twins.takeLivePage):
    /// the stage says so over the picture of it, until it has a page again.
    @Published var away = false

    private var watch: [NSKeyValueObservation] = []

    /// The toolbar meets the header, which can be a different colour from
    /// the page. Sample only when that toolbar is in use (#2250).
    private var needsTopColor = true
    private var colorRequest = 0

    private func takeColor() {
        needsTopColor = true
        refreshPageColor()
    }

    /// A background load may finish with no window to sample. Try again
    /// when the page or the site-only toolbar comes back into view.
    func refreshPageColor() {
        // WebKit can report white before it presents even a dark page.
        guard needsTopColor, let web = built, !web.unpainted, !web.isLoading, web.url != nil else { return }
        guard services.prefs.tintsAddress, services.prefs.toolbar else {
            // A little window also uses the page background under its line.
            let color: NSColor? = web.underPageBackgroundColor ?? web.themeColor
            if color != pageColor { pageColor = color }
            return
        }
        guard web.bounds.width > 8, web.window != nil else { return }
        needsTopColor = false
        colorRequest &+= 1
        let request = colorRequest, document = documentGeneration
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: web.isFlipped ? 0 : web.bounds.height - 2, width: web.bounds.width, height: 2)
        config.snapshotWidth = 96
        web.takeSnapshot(with: config) { [weak self, weak web] image, _ in
            MainActor.assumeIsolated {
                guard let self, let web, self.built === web, self.documentGeneration == document,
                      self.colorRequest == request else { return }
                guard web.window != nil, let image, let color = Tab.commonColor(in: image) else {
                    self.needsTopColor = true
                    // Looked at, with no colour of its own: not the last page's.
                    if web.window != nil, image != nil, self.pageColor != nil { self.pageColor = nil }
                    return
                }
                if color != self.pageColor { self.pageColor = color }
            }
        }
    }

    /// The colour most of a strip is, its logos and links aside.
    nonisolated static func commonColor(in image: NSImage) -> NSColor? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var counts: [UInt32: Int] = [:]
        for i in 0..<(w * h) where px[i * 4 + 3] > 250 {
            let key = UInt32(px[i * 4]) << 16 | UInt32(px[i * 4 + 1]) << 8 | UInt32(px[i * 4 + 2])
            counts[key, default: 0] += 1
        }
        guard let (key, n) = counts.max(by: { $0.value < $1.value }), n * 3 >= w * h else { return nil }
        return NSColor(srgbRed: CGFloat(key >> 16 & 255) / 255, green: CGFloat(key >> 8 & 255) / 255,
                       blue: CGFloat(key & 255) / 255, alpha: 1)
    }

    /// A tab that has never been anywhere shows the address field instead of a
    /// page. It still owns a web view — built now, warm by the time it's needed.
    var isBlank: Bool { address == nil && page == nil }
    /// A tab with a web page — loaded, on its way or asleep — as opposed to
    /// an empty one or one of Search's own pages.
    var isWeb: Bool { address != nil && !showsMarkdown }

    @Published private(set) var markdown: MarkdownDocument?
    var remoteMarkdownResponse: HTTPURLResponse?
    private(set) var showsMarkdown = false
    // Retain native selection and undo when SwiftUI takes the editor off stage.
    var markdownEditor: MarkdownEditor?
    // Entries beyond the live WebKit list, when a native document splits it.
    // Keep URLs rather than the old web view or a local file's read access.
    private var markdownBack: [URL] = []
    private var markdownForward: [URL] = []

    private func clearMarkdownHistory() {
        guard !markdownBack.isEmpty || !markdownForward.isEmpty else { return }
        markdownBack = []
        markdownForward = []
        steps()
    }

    private func historyEndingHere(back: Bool) -> [URL] {
        let list = built?.backForwardList
        let items = back ? (list?.backList ?? []) : Array((list?.forwardList ?? []).reversed())
        // Between two quick steps the destination may not have committed yet.
        let urls = items.map(\.url) + [list?.currentItem?.url ?? address].compactMap { $0 }
        return urls.filter { ["file", "http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    func canOpenMarkdown(_ url: URL) -> Bool {
        guard url.isFileURL, !agent, let browser = delegate as? Browser,
              LocalMarkdown.accepts(url, enabled: browser.prefs.localMarkdown) else { return false }
        return browser.tabs.contains(where: { $0 === self })
    }

    /// A document owns its surface, never the web view configured for sites.
    private func openMarkdown(_ url: URL) -> Bool {
        guard canOpenMarkdown(url) else { return false }
        if built != nil {
            var visited = historyEndingHere(back: true)
            if visited.last == url {
                // Reloading a raw file with the setting just enabled.
                visited.removeLast()
                markdownForward += historyEndingHere(back: false).dropLast()
            }
            markdownBack += visited
        }
        discard()
        committed = nil
        showsMarkdown = true
        loading = true
        title = url.lastPathComponent
        steps()
        let token = loadGeneration
        let read = Task.detached(priority: .userInitiated) { Result { try MarkdownDocument.preload(url: url) } }
        Task { [weak self] in
            let result = await read.value
            guard let self, loadGeneration == token, showsMarkdown else { return }
            loading = false
            switch result {
            case .success(let loaded):
                markdown = MarkdownDocument(loaded: loaded)
            case .failure(let error):
                failure = error.localizedDescription
            }
            (delegate as? Browser)?.objectWillChange.send()
        }
        return true
    }

    func saveMarkdownCopy(_ document: MarkdownDocument, to destination: URL) throws {
        try document.saveAs(to: destination)
        // The panel belongs to the document that opened it.
        if markdown === document {
            address = document.url
            title = document.url.lastPathComponent
        }
    }

    func takeMarkdown(_ document: MarkdownDocument, editor: MarkdownEditor?) {
        showsMarkdown = true
        markdown = document
        markdownEditor = editor
        address = document.url
        title = document.url.lastPathComponent
    }

    func leaveMarkdown() -> Bool {
        guard showsMarkdown else { return true }
        guard reviewMarkdownChanges() else { return false }
        markdownEditor = nil
        markdown = nil
        showsMarkdown = false
        loading = false
        (delegate as? Browser)?.objectWillChange.send()
        return true
    }

    // MARK: - Search's own pages (see InternalPages.swift)

    /// Settings, History and the rest, shown in this tab in place of a web
    /// page. Never with a web view behind it.
    @Published private(set) var page: InternalPage?
    /// The pages Back and Forward go to, between Search's own pages.
    private var trail: [InternalPage] = []
    private var ahead: [InternalPage] = []
    /// The page this tab left for the web: Back from the first web page
    /// comes back to it, as Back from a link in chrome://history does.
    private var behind: InternalPage?

    /// What the field shows for this tab, and what is copied.
    var shownURL: URL? { page?.url ?? address }

    /// Go to one of Search's own pages. `stepping`: whether the page it
    /// leaves is one Back comes back to — not for another section of the
    /// same page, which only moves the address.
    func show(_ next: InternalPage, stepping: Bool = true) {
        guard leaveMarkdown() else { return }
        clearMarkdownHistory()
        if let page, page != next, stepping, page.kind != next.kind {
            trail.append(page)
            ahead = []
        }
        // A web page in this tab is let go of: these pages have no web view
        // behind them, and a tab with both would have two things to go back to.
        if address != nil || built != nil {
            discard()
            address = nil
            committed = nil
            held = nil
            pending = nil
            memory = nil
            picture = nil
            cover = nil
            failure = nil
            loading = false
            reader = false
            behind = nil
            trail = []
            ahead = []
        }
        draft = ""
        page = next
        title = next.title
        adoptIcon()
        steps()
    }

    /// Back and Forward as this tab has them now.
    private func steps() {
        let webBack = built?.canGoBack == true || !markdownBack.isEmpty
        let back = page != nil ? !trail.isEmpty : webBack || behind != nil || (failedAt != nil && committed != nil)
        let forward = page != nil ? !ahead.isEmpty : (built?.canGoForward ?? false) || !markdownForward.isEmpty
        if canGoBack != back { canGoBack = back }
        if canGoForward != forward { canGoForward = forward }
    }

    /// The title if the page has offered one, the address until it does. A tab
    /// that says nothing at all for the first second of every load is a tab you
    /// can't find your way back to.
    var label: String {
        if let name, !name.isEmpty { return name }
        if let page { return page.title }
        if atPinnedPage, let pinTitle, !pinTitle.isEmpty { return pinTitle }
        if popup, let host = address?.host(), !host.isEmpty {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        if let worn { return worn }
        if !title.isEmpty { return title }
        if let address { return Address.pretty(address) }
        return "New Tab"
    }

    init(services: PageServices, shy: Bool = false, bench: Bool = false, configuration: WKWebViewConfiguration? = nil) {
        self.services = services
        self.shy = shy
        self.bench = bench
        let configuration = configuration ?? services.configuration(shy: shy)
        made = configuration
        store = configuration.websiteDataStore
        if Store.testing { Tab.live.add(self) }
    }

    /// A tab of space `space` whose configuration is made only when its
    /// page is: one brought back from the last session, most of which are
    /// never opened before the next quit.
    init(services: PageServices, space: UUID) {
        self.services = services
        shy = false
        bench = false
        store = Spaces.store(for: space)
        if Store.testing { Tab.live.add(self) }
    }

    /// A tab only drawn, never loaded: another profile's, read from its
    /// files for a swipe to show (PeekBeyond). It doesn't open or wake that
    /// profile's store, with its cookies, for a picture: it has an empty
    /// one of no profile's, so that even a load by mistake would carry
    /// nothing of either profile.
    init(services: PageServices, drawing: Void) {
        self.services = services
        shy = false
        bench = false
        store = Tab.drawingStore
        if Store.testing { Tab.live.add(self) }
    }

    /// The store of every tab only drawn (init(drawing:)): kept in memory
    /// alone, and shared by them all.
    static let drawingStore = WKWebsiteDataStore.nonPersistent()

    /// Every tab still in memory, on a test run, for the bench's `alive`
    /// (Tests/memory_close.py): a tab closed and still counted here is
    /// held by something, and so may be its page.
    static let live = NSHashTable<Tab>.weakObjects()

    private func followPullRequests() {
        pullRequestPreference = services.prefs.$showsPullRequestStatus.dropFirst().sink { [weak self] on in
            if on {
                self?.readPullRequestStatus(enabled: true)
            } else {
                self?.clearPullRequestStatus()
            }
        }
    }

    private func build() -> PageView {
        // Here rather than in Web.configuration: a tab's configuration is
        // made with the tab, often long before its page, and a site or an
        // extension can hand over one of its own.
        Web.systemAndWebFonts(configuration.preferences)
        FrameRate.apply(to: configuration.preferences)
        ClickIDs.apply(to: configuration.preferences, shy: shy)
        // Born at the size pages last had in a window, not at none: WebKit's
        // PDF viewer fits the pages to the width it has as it first lays
        // them out and keeps that scale through every resize, so a PDF
        // opened in a tab behind (a link's Open in New Tab) fitted a
        // zero-wide view and stayed a thin strip that zoom couldn't bring
        // to a readable size (#2488). An HTML page lays out again anyway.
        let make = { PageView(frame: NSRect(origin: .zero, size: PageView.lastSize), configuration: self.configuration) }
        let web = if #available(macOS 15.4, *) { Extensions.page(configuration, make) } else { make() }
        if ClearPages.on { ClearPages.apply(web) }
        // The trackpad pinch is WebKit's own: it magnifies what is on screen
        // and lets you move around inside it, the way pinching does everywhere
        // else on a Mac. ⌘+ and ⌘- are the other thing — they lay the page out
        // again at a bigger size — and both are worth having.
        web.allowsMagnification = true
        // WebKit's own two-finger swipe stays off. It drags the page across
        // the window with a picture of the last one behind it; ours is in
        // PageView, and it moves nothing but a disc.
        web.allowsBackForwardNavigationGestures = false
        Swipe.calm(web)
        web.onPull = { [weak self] pull in self?.pull = pull }
        web.leave = leave
        web.onTouch = { [weak self] in self?.uncover() }
        web.onWheelZoom = { [weak self] factor in self?.magnify(by: factor) }
        web.onMenuClosed = { [weak self] in self?.popupGesture.menuClosed() }
        web.onKeys = { [weak self] in if let self { self.onKeys?(self) } }
        web.searchName = { [weak self] in self?.searchName?() }
        web.bookmarked = { [weak self] in self.flatMap { $0.isKept?($0) } ?? false }
        web.onBookmark = { [weak self] in if let self { self.onBookmark?(self) } }
        web.groundTitle = { [weak self] in self.flatMap { $0.groundTitle?($0) } }
        web.onGround = { [weak self] in if let self { self.onGround?(self) } }
        web.translating = { [weak self] in self.map { $0.translator != nil && $0.translation?.failed != true } ?? false }
        web.onTranslate = { [weak self] in self?.toggleTranslation() }
        web.onImage = { [weak self] url, copy in
            guard let self else { return }
            self.onImageItem?(self, url, copy)
        }
        web.pictureItems = { [weak self] url in
            guard let self else { return [] }
            return self.onPictureItems?(self, url) ?? []
        }
        web.onSearch = { [weak self] text in
            guard let self else { return }
            self.onSearch?(self, text)
        }
        web.onGoTo = { [weak self] url in
            guard let self else { return }
            self.onGoTo?(self, url)
        }
        web.onOpenStep = { [weak self] url, foreground in
            guard let self else { return }
            self.onOpenHistory?(self, url, foreground)
        }
        web.onAttached = { [weak self] in self?.refreshPageColor() }
        web.onFirstFrame = { [weak self] in
            self?.painted = true
            self?.takeColor()
            // A tab waking from sleep: this view is the page coming back.
            // WebKit puts a page back where it was scrolled to as it first
            // lays it out, which is ahead of this, so nothing moves under the
            // picture of the old page once it goes. It goes when the page has
            // faded in under it, not as that starts: both would be part
            // see-through, and the window's ground would show between them.
            // The half second after the commit (see Browser.didCommit) is
            // for a page that never says.
            self?.uncover(after: Motion.seconds(PageView.fadeIn))
        }
        web.holdForFirstFrame()
        painted = !web.unpainted
        // Pages follow the appearance of the window they are drawn in, and the
        // window follows Settings › Appearance — so a site that honours
        // prefers-color-scheme goes dark with the frame, and not otherwise.
        // Safari's Develop menu can reach it, and so can the page's own
        // Inspect Element — a configuration handed over by an opener included.
        Web.inspectable(web)
        web.attach(to: services)
        InWindowFullScreen.update(web)
        NativePiP.allow(web.configuration.preferences)
        web.navigationDelegate = delegate
        web.uiDelegate = uiDelegate(delegate)
        services.web.watchScreen(web)
        callWatch?.stop()
        callWatch = CallWatch(web) { [weak self, weak web] in
            guard let self, let web, web === self.built else { return }
            let now = StageView.onCall(web)
            if self.onCall != now { self.onCall = now }
            let held = self.keepPaused(web)
            if self.capture != held { self.capture = held }
            self.settleAwake()
        }
        if !shy { PageNotifications.provide(web) }

        // Each name is cleared before being claimed — registering one twice is
        // a hard crash rather than an error. A tab opened by a link gets a
        // controller of its own (Browser's createWebViewWith), never its
        // opener's.
        let controller = web.configuration.userContentController
        Web.release(controller)
        WebMIDI.install(on: controller)
        controller.add(relay, contentWorld: Web.world, name: ScrollRelay.name)
        controller.add(veils_, contentWorld: Web.world, name: VeilRelay.name)
        controller.add(images, contentWorld: Web.world, name: ImageRelay.name)
        controller.add(selections, contentWorld: Web.world, name: SelectionRelay.name)
        controller.add(media, contentWorld: Web.world, name: MediaKeys.name)
        controller.add(shop, contentWorld: Web.world, name: StoreRelay.name)
        controller.add(iconChanges, contentWorld: Web.world, name: IconRelay.name)
        controller.add(forms, contentWorld: Web.world, name: FormRelay.name)
        controller.add(cardRelay, contentWorld: Web.world, name: CardRelay.name)
        controller.add(services.web.drafts, contentWorld: Web.world, name: PageDrafts.name)
        controller.add(services.web.ambient, contentWorld: Web.world, name: YouTubeAmbient.name)
        controller.addScriptMessageHandler(passkeyRelay, contentWorld: Web.world, name: PasskeyRelay.name)
        hovered.tab = self
        controller.add(hovered, contentWorld: .defaultClient, name: HoveredLink.name)
        controller.add(middles, contentWorld: Web.world, name: MiddleRelay.name)
        controller.add(dusk, contentWorld: Web.world, name: DuskRelay.name)
        controller.add(translateRelay, contentWorld: Web.world, name: TranslateRelay.name)
        meetPiP.tab = self
        controller.add(meetPiP, contentWorld: Web.world, name: MeetPiPRelay.name)
        PopupGestureRelay.install(on: controller)
        services.web.shield.protect(controller)
        built = web
        followPullRequests()
        // Set before loadAndVerify gives this view a page: a tab restored or
        // woken muted must not make its first sound while that page boots.
        if muted { Muter.set(true, on: web) }
        arm(hiding: veils)

        watch = [
            web.observe(\.title, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.title = self?.built?.title ?? ""
                    // Its full-screen window keeps its name (FullScreenTitle.swift).
                    if let page = self?.built, page.fullscreenState == .inFullscreen { FullScreenTitle.follow(page) }
                }
            },
            web.observe(\.url, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let fresh = self.built?.url else { return }
                    // about:blank is never a destination. Putting a pinned tab
                    // to sleep loads it deliberately to make WebKit give the
                    // page back — and letting that overwrite the address is how
                    // a pinned tab lost the only thing that could bring it
                    // back, and vanished from the session altogether.
                    guard fresh.absoluteString != "about:blank" else { return }
                    if self.held != nil {
                        if fresh == self.heldOver { return }
                        self.held = nil
                    }
                    // WebKit going back to the page underneath a failed load
                    // is not a move: the tab keeps saying where it failed.
                    // Anything else — a new load, the page's own pushState —
                    // is, and the failed address goes.
                    if self.failedAt != nil {
                        if fresh == self.committed { return }
                        self.failedAt = nil
                    }
                    // By site, port included: localhost:3000 to localhost:5173
                    // is another project, with another icon. Another path on
                    // the same host may be another app, with one of its own.
                    let moved = Favicons.site(fresh) != self.address.flatMap(Favicons.site)
                        || fresh.path() != self.address?.path()
                    self.address = fresh
                    // Within the same origin — history.pushState, a fragment —
                    // the page on screen is the one at the new address.
                    if let now = self.committed, now.scheme == fresh.scheme, now.host() == fresh.host(), now.port == fresh.port {
                        self.committed = fresh
                    }
                    if moved { self.adoptIcon() }
                    if self.services.prefs.showsPullRequestStatus, self.built?.isLoading == false {
                        self.readPullRequestStatus(enabled: true)
                    }
                    // A darkened page that moved to another address of its
                    // own is watched again for a while (see Dusk.swift).
                    if self.dusked, !moved { self.built?.evaluateInSearch("window.__officeDusk && window.__officeDusk.again()") }
                }
            },
            web.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.takeColor() }
            },
            web.observe(\.themeColor, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.takeColor() }
            },
            web.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.loading = self?.built?.isLoading ?? false
                    // Drawn: the colour along its top (takeColor).
                    if self?.loading == false {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.takeColor() }
                    }
                }
            },
            web.observe(\.canGoBack, options: [.new]) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    // Returning from Markdown starts this web view at one page.
                    // Following a different link replaces the old forward path.
                    if web.canGoBack { self?.markdownForward.removeAll() }
                    self?.steps()
                }
            },
            web.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.steps() }
            },
            // A page's full screen, as WebKit has it. In once its own window
            // has the page (a placeholder is left in ours, so the chrome going
            // away resizes nothing the page sees); back as soon as it starts
            // to give it back, while that window still covers ours: the
            // chrome is then in place before the page returns, and the page
            // is laid out once, at the size it had, where WebKit's animation
            // lands it. The page's own fullscreenchange (Forms.swift) comes
            // after each and changes nothing.
            web.observe(\.fullscreenState, options: [.new]) { [weak self, weak web] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let page = web, self.built === page else { return }
                    let state = page.fullscreenState
                    let on = state == .inFullscreen
                    if self.immersed != on { self.immersed = on }
                    if state == .inFullscreen {
                        if page.leavesInWindowFullScreenOnEntry {
                            page.leavesInWindowFullScreenOnEntry = false
                            InWindowFullScreen.leave(page)
                        } else if page.usesInWindowFullScreen {
                            InWindowFullScreen.syncSession(page)
                        } else {
                            FullScreenTitle.follow(page)
                        }
                    }
                    // Home behind another tab: its stage puts it away.
                    if state == .notInFullscreen {
                        page.leavesInWindowFullScreenOnEntry = false
                        InWindowFullScreen.ended(page)
                        page.superview?.needsLayout = true
                        if page.usesInWindowFullScreen != page.pageServices.settings.bool(forKey: InWindowFullScreen.key) {
                            DispatchQueue.main.async { [weak page] in
                                if let page { InWindowFullScreen.update(page) }
                            }
                        }
                    }
                }
            },
        ]

        relay.tab = self
        veils_.tab = self
        forms.tab = self
        cardRelay.tab = self
        images.tab = self
        selections.tab = self
        media.tab = self
        shop.tab = self
        iconChanges.tab = self
        middles.tab = self
        dusk.tab = self
        translateRelay.tab = self
        ears.watch(web) { [weak self] on in self?.heard(on) }
        return web
    }

    /// Between two fifths and three times, which is as far as a page is worth
    /// pushing in either direction. A PDF goes as far as WebKit's own bar
    /// over it does, a fifth to six times: there the zoom is the PDF's scale,
    /// where 1 is the paper's actual size, and on a wide window three times
    /// that left the page not much wider than the window (idea 749).
    func magnify(to value: CGFloat) {
        if page != nil {
            magnifyOwn(to: value)
            return
        }
        let pdf = showsPDF
        let wanted = pdf ? min(Tab.pdfZooms.upperBound, max(Tab.pdfZooms.lowerBound, value)) : min(3, max(0.4, value))
        guard abs(wanted - web.pageZoom) > 0.004 else { return }
        web.stopSmartZoom()
        web.pageZoom = wanted
        zoom = wanted
        // A PDF's scale says nothing about the size its site's pages are
        // read at: kept for the site, 400% of a paper would open its
        // pages at 300%.
        if !pdf { rememberZoom() }
        onZoom?(self, wanted)
    }

    /// WebKit's own limits for a PDF's scale (UnifiedPDFPlugin's minimum and
    /// maximum zoom), which its bar's − and + stop at.
    static let pdfZooms: ClosedRange<CGFloat> = 0.2...6

    /// Whether the page is a PDF that WebKit draws itself, its bar over it.
    var showsPDF: Bool {
        guard let web = built, web.responds(to: NSSelectorFromString("_isDisplayingPDF")) else { return false }
        return (web.value(forKey: "_isDisplayingPDF") as? Bool) == true
    }

    func magnify(by factor: CGFloat) {
        if page != nil {
            magnifyOwn(to: zoom * factor)
            return
        }
        magnify(to: web.pageZoom * factor)
    }

    /// ⌘0 undoes both kinds of zoom at once — whichever one you reached for —
    /// back to the size every site starts at.
    func resetZoom() {
        if page != nil {
            magnifyOwn(to: 1)
            return
        }
        web.stopSmartZoom()
        // A PDF back to its actual size, as the PDF's own Actual Size does.
        magnify(to: showsPDF ? 1 : defaultZoom)
        guard web.magnification != 1 else { return }
        web.magnification = 1
        onZoom?(self, 1)
    }

    private func magnifyOwn(to value: CGFloat) {
        let wanted = min(3, max(0.4, value))
        guard abs(wanted - zoom) > 0.004 else { return }
        zoom = wanted
        onZoom?(self, wanted)
    }

    // MARK: - taking things off the page

    /// What gets injected into the *next* document: the scroll reporter, the
    /// pointing mode, and this site's stylesheet of things you have hidden. The
    /// stylesheet goes in before the document has a body, so nothing is ever
    /// seen arriving and then leaving again.
    /// `to`: where the next document comes from, when that isn't the page up
    /// now (a navigation just decided). Dark pages hand that one site's
    /// answer over, and nothing at all to a page that isn't to be darkened.
    func arm(hiding css: String, to url: URL? = nil) {
        veils = css
        guard let controller = contentController else { return }
        var scripts: [WKUserScript] = []
        func add(_ source: String, _ time: WKUserScriptInjectionTime, mainFrameOnly: Bool, in world: WKContentWorld,
                 line: UInt = #line) {
            scripts.append(Armed.script(source, time, mainFrameOnly: mainFrameOnly, in: world, line: line))
        }
        add(PopupGestureRelay.script, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        add(ScrollRelay.script, .atDocumentEnd, mainFrameOnly: true, in: Web.world)
        // At the start, so its pageshow runs ahead of the page's own
        // (see KeptScroll.swift).
        add(KeptScroll.script, .atDocumentStart, mainFrameOnly: true, in: Web.world)
        add(Veiling.picker, .atDocumentStart, mainFrameOnly: true, in: Web.world)
        add(PageDrafts.script, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        // Every frame: one that loaded while hidden takes the page's zoom
        // once shown (see FrameZoom.swift).
        add(FrameZoom.script, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        // Every frame: the Return that picks a composed word (Chinese,
        // Japanese input) isn't a page's "send" (CompositionReturn.swift).
        add(CompositionReturn.script, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        add(ModernKeys.pageScript, .atDocumentEnd, mainFrameOnly: true, in: Web.world)
        // Every frame: one of the page's own origin offers its sign-in's
        // boxes the page's accounts; any other returns at once (see the
        // script's first lines).
        add(FormRelay.script, .atDocumentEnd, mainFrameOnly: false, in: Web.world)
        // The form script looks at boxes for your card only with Fill in
        // your contact details on.
        if FormRelay.contacts || FormRelay.cards {
            add(FormRelay.contactsOn, .atDocumentStart, mainFrameOnly: true, in: Web.world)
        }
        // Cards and addresses saved in Search: the form script looks at
        // boxes for a card, and a payment frame of another origin runs its
        // own small script (CardRelay). Nothing of it with that off.
        if FormRelay.cards {
            add(CardRelay.cardsOn, .atDocumentStart, mainFrameOnly: false, in: Web.world)
            add(CardRelay.frameScript, .atDocumentEnd, mainFrameOnly: false, in: Web.world)
        }
        add(IconRelay.script, .atDocumentEnd, mainFrameOnly: true, in: Web.world)
        if AutoScroll.on {
            add(AutoScroll.script, .atDocumentEnd, mainFrameOnly: true, in: Web.world)
        }
        // Every frame: an embedded video takes its keys in its own document.
        if VideoKeys.on {
            add(VideoKeys.script, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        }
        // Every frame: a swipe over an embedded map is the map's, and only the
        // map's own document can say so.
        add(Swipe.watch, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        if #available(macOS 15.4, *),
           extensionOwner.contexts.values.contains(where: { $0.hasPermission(.contextMenus) }) {
            add(ImageRelay.keepMenu, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        }
        add(ImageRelay.watch, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        // Every frame: Go to a selected address needs the selection as the
        // menu opens, not as its item is chosen (GoToSelection.swift).
        add(SelectionRelay.watch, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        // Every frame, in Search's world: a paused video gives the media keys
        // back (see MediaKeys.swift).
        add(MediaKeys.watch, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        // Every frame, so a video WebKit paused as the page went out of sight
        // still floats, including embedded players (see Isolate.watch).
        add(Isolate.watch, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        // Only while Settings says so: off, pages get nothing of it.
        if ScrolledPast.on {
            add(ScrolledPast.watch, .atDocumentStart, mainFrameOnly: true, in: Web.world)
        }
        // The store's "Add to Search" only where Search can add extensions.
        // Before macOS 15.4 it was drawn all the same, and pressing it did
        // nothing at all; Settings › Extensions says what they need instead.
        if #available(macOS 15.4, *) {
            add(StoreRelay.script, .atDocumentEnd, mainFrameOnly: true, in: Web.world)
        }
        // Only while Settings says so: off, pages get nothing at all.
        if HoveredLink.on {
            add(HoveredLink.script, .atDocumentStart, mainFrameOnly: false, in: .defaultClient)
        }
        // The main frame only: a middle-click on a link inside an ad iframe is
        // that frame's own business, and its link is not this tab's to open.
        add(MiddleRelay.watch, .atDocumentStart, mainFrameOnly: true, in: Web.world)
        // Every frame, in the page's own world and ahead of its scripts: a
        // live player's speed nudges go through it (see LiveRate.swift).
        add(LiveRate.script, .atDocumentStart, mainFrameOnly: false, in: .page)
        // Only on Meet, with Settings › Videos › Google Meet's own mini
        // window on: Chrome's little window for a call (see MeetPiP.swift).
        if MeetPiP.applies(url ?? pageAddress) {
            add(MeetPiP.page, .atDocumentStart, mainFrameOnly: true, in: .page)
            add(MeetPiP.bridge, .atDocumentStart, mainFrameOnly: true, in: Web.world)
        }
        // Only a site let reach servers on this Mac (see LocalServers.swift).
        if let local = LocalServers.script(for: url ?? pageAddress, shy: shy) {
            add(local, .atDocumentStart, mainFrameOnly: true, in: .page)
        }
        // Every frame, in the page's own world: a page an extension lists
        // reaches it as chrome.runtime (see ExtensionExternal.swift).
        if #available(macOS 15.4, *), let external = ExtensionExternal.script(for: extensionOwner) {
            add(external, .atDocumentStart, mainFrameOnly: false, in: .page)
        }
        // Every frame, in the page's own world: an extension's script there
        // reads its own address as in Chrome, not masked (see
        // ExtensionPageScript.unmask). Only with an extension that makes a
        // file web-accessible.
        if #available(macOS 15.4, *), let unmask = ExtensionPageScript.unmask(for: extensionOwner) {
            add(unmask, .atDocumentStart, mainFrameOnly: false, in: .page)
        }
        // Passkeys stand in the page's own world — they replace the page's
        // functions — and reach Search through a bridge in Search's, off or on:
        // an extension's page script can carry the patch either way (see
        // Passkeys.swift and ExtensionShims.passkeys).
        if !FormRelay.passkeysOffered {
            // A security key still works with passkeys off: Search's handling
            // goes first, and the off patch hands it only what a key answers.
            if Passkeys.securityKeysPossible {
                add(PasskeyRelay.keysOnly, .atDocumentStart, mainFrameOnly: false, in: .page)
            }
            add(FormRelay.withoutPasskeys, .atDocumentStart, mainFrameOnly: false, in: .page)
        } else {
            add(PasskeyRelay.page, .atDocumentStart, mainFrameOnly: false, in: .page)
        }
        add(PasskeyRelay.bridge, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        // Only with Settings › Privacy › Let sites ask to read a MIDI
        // keyboard on, and never in a private tab: otherwise pages don't
        // see Web MIDI at all (see WebMIDI.swift).
        if WebMIDI.offered(shy: shy) {
            add(WebMIDI.bridge, .atDocumentStart, mainFrameOnly: true, in: Web.world)
            add(WebMIDIScript.source, .atDocumentStart, mainFrameOnly: true, in: .page)
        }
        // Every frame but the top, only while Translate Page is switched on:
        // a frame of another site says it's there, to be translated too.
        if PageTranslator.enabled {
            add(PageTranslator.announce, .atDocumentEnd, mainFrameOnly: false, in: Web.world)
        }
        // Only while it is on and not paused: otherwise pages get nothing
        // (see Dusk.swift). Before the document, so a site known to be light
        // is never seen white. Every frame: a frame darkens its own document,
        // led by its page.
        if let dusk = services.web.appearance.script(for: Dusk.host(of: url ?? pageAddress)) {
            add(dusk, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        }
        // A picture opened on its own sits on grey, not white (ImageBackdrop.swift).
        add(ImageBackdrop.script, .atDocumentStart, mainFrameOnly: true, in: Web.world)
        // An XML file or a feed drawn as a tree, and JSON set out (DataPages.swift).
        add(DataPages.script, .atDocumentEnd, mainFrameOnly: true, in: Web.world)
        // YouTube's ads, while Shield is on for the site this tab is on
        // (see YouTubeAds.swift). Every frame; each script does nothing in a
        // frame that isn't YouTube's.
        scripts += YouTubeAds.scripts(for: Dusk.host(of: url ?? pageAddress))
        // Resume after an ad even where Shield is paused (#2794).
        add(YouTubePlayback.script(hosts: YouTubeAds.hostsThisRun), .atDocumentStart, mainFrameOnly: false, in: .page)
        // YouTube's settings menu stops at its end instead of scrolling the
        // page on (YouTubeMenus, idea 1492). Shield on or off; every frame,
        // for players embedded elsewhere; nothing in a frame not YouTube's.
        add(YouTubeMenus.script, .atDocumentStart, mainFrameOnly: false, in: Web.world)
        // Shorts use the Ambient mode choice from regular videos when they
        // have none of their own (YouTubeAmbient). Shield on or off. The
        // cookie is site-wide, so only the main frame asks for it.
        add(YouTubeAmbient.script, .atDocumentStart, mainFrameOnly: true, in: Web.world)
        if let built, let script = services.web.shield.responseScript(for: url ?? pageAddress, in: built) {
            scripts.append(script)
        }
        // The few sites whose ad-blocker test Shield answers (AdWalls.swift).
        scripts += AdWalls.scripts(for: Dusk.host(of: url ?? pageAddress))
        if !css.isEmpty {
            add(Veiling.style(css), .atDocumentStart, mainFrameOnly: true, in: Web.world)
        }
        // Your own style for this site, the same way and in the same place:
        // only with the setting on, and only a site you wrote one for (see
        // SiteStyles.swift).
        if let style = services.web.styles.css(on: SiteStyles.host(of: url ?? pageAddress)) {
            add(SiteStyles.script(style), .atDocumentStart, mainFrameOnly: true, in: Web.world)
        }
        // Your own page scripts from Store.folder/Scripts (UserScripts.swift):
        // off by default, never in private tabs or an agent's tab, isolated
        // from Web.world.
        if !agent {
            scripts += services.web.scripts.scripts(for: url ?? pageAddress, shy: shy)
        }
        // A woken page's sessionStorage, back before its scripts (KeptSession).
        // Made here rather than through Armed, whose cache held the
        // page's storage (up to 512 KB) after the page committed and its tab
        // closed. It saved only a resend of the scripts between a
        // wake and its commit, when arm runs again for a redirect.
        if let kept = KeptSession.script(for: self) {
            scripts.append(WKUserScript(source: kept, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Web.world))
        }
        // Its place in a part of the page that scrolls by itself (KeptPlace).
        if let place = KeptPlace.script(for: self) {
            scripts.append(WKUserScript(source: place, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Web.world))
        }
        // Only while a developer tools package has a tool open on this tab
        // (DevToolsPackages.swift).
        scripts += DevToolsPackages.scripts(for: self)
        // The same scripts as the document before's, the usual case, are
        // left where they are: taken out and put back, every one was sent to
        // the page's process again on every link followed.
        guard !controller.userScripts.elementsEqual(scripts, by: ===) else { return }
        controller.removeAllUserScripts()
        scripts.forEach(controller.addUserScript)
    }

    /// The next document's scripts again, as they now stand.
    func rearm() { arm(hiding: veils) }

    /// The same stylesheet, for the page that is already up.
    func applyVeils(_ css: String) {
        built?.evaluateInSearch(Veiling.style(css))
    }

    /// Whether what `selector` names is still on screen once the stylesheet
    /// is worn: the page can keep a thing there with its own
    /// `style="… !important"`, and "Hidden" was said of it all the same
    /// (#1270). Asked after `applyVeils`, which the page runs first. Nothing
    /// matching is not "still there".
    func stillShows(_ selector: String, then: @escaping (Bool) -> Void) {
        guard let built else { return then(false) }
        built.callInSearch("""
            try {
              var el = document.querySelector(selector);
              return !!el && getComputedStyle(el).display !== 'none';
            } catch (e) { return false; }
            """, arguments: ["selector": selector]) { shows in then(shows as? Bool ?? false) }
    }

    /// `shaping`: a drag moves or resizes what is outlined, a click still
    /// hides it (Settings › Browsing › Pages).
    func startPicking(shaping: Bool = false) {
        web.evaluateInSearch("window.__officeVeil && window.__officeVeil.on(\(shaping))")
    }
    func stopPicking() { web.evaluateInSearch("window.__officeVeil && window.__officeVeil.off()") }

    func foundSignIn() { onSignIn?(self) }

    /// From the page, in CSS pixels; passed on in points. Page zoom is the
    /// only scale between the two that matters here.
    /// `passwords`: a box of a sign-in with a password, not one only for
    /// passkeys. `name`: the name box of a sign-in that asks for the
    /// password on the next page.
    /// The host of the frame the sign-in box with the caret is in, when it
    /// isn't the page itself: an offer is only made from the page's own site
    /// (ApplePasswordsOffer). Set before `fieldFocused` by FormRelay.
    var fieldFrameHost: String?
    /// The caret's stay in the box it is in, a new one each time it comes to
    /// a box (Forms.swift's `visit`): a scroll or a click there says the same.
    /// Set before `fieldFocused`, as the frame is.
    var fieldVisit: String?

    // MARK: cards (Cards.swift)

    /// The frame the card box with the caret is in: the page's own (nil
    /// frame info means the page) or a payment frame CardRelay let through.
    /// A pick fills that frame and no other.
    var fieldFrame: WKFrameInfo?
    /// A payment frame of another origin has the caret in a card box: the
    /// page's own "no box here", about the frame's element, isn't heard.
    private(set) var cardFrameFocused = false
    /// Payment frames that had the caret in a card box, newest last: asked
    /// for the card typed in when the page sends its form (cardSent).
    private var cardFrames: [WKFrameInfo] = []
    /// A card typed into the page (or a payment frame) and sent: the site,
    /// then the card's details by kind. Browser offers to save it.
    var onCardSent: ((Tab, String, [String: String]) -> Void)?

    func cardFrameLeft() { cardFrameFocused = false }

    // MARK: same-site sign-in frames (#2320)

    /// A cross-origin same-site sign-in frame (such as idmsa.apple.com inside
    /// appstoreconnect.apple.com) has the caret in a sign-in or code box.
    private(set) var signInFrameFocused = false
    private var signInFrameToken = 0
    private var signInFrameState: (frame: WKFrameInfo, rect: CGRect, passwords: Bool, name: Bool, wide: Bool, code: Bool, typed: String)?

    func signInFrameLeft() {
        signInFrameFocused = false
        signInFrameState = nil
    }

    func signInFrameMoved(_ offset: CGPoint) {
        guard signInFrameFocused, let state = signInFrameState else { return }
        let origin = state.frame.securityOrigin
        guard FormRelay.sameSiteFrame(scheme: origin.protocol, host: origin.host, as: pageAddress) else {
            signInFrameLeft()
            fieldFrame = nil
            fieldFrameHost = nil
            fieldFocused(nil)
            return
        }
        fieldFrameHost = origin.host
        fieldFrame = state.frame
        fieldFocused(state.rect.offsetBy(dx: offset.x, dy: offset.y),
                     passwords: state.passwords, name: state.name, wide: state.wide, code: state.code, typed: state.typed)
    }

    func signInFrameFocus(_ frame: WKFrameInfo, body: [String: Any]) {
        let origin = frame.securityOrigin
        guard FormRelay.sameSiteFrame(scheme: origin.protocol, host: origin.host, as: pageAddress,
                                      ancestors: body["ancestors"] as? [String]) else { return }
        let typing = body["typing"] as? Bool ?? false
        if self.typing != typing { self.typing = typing }
        guard let inner = body["rect"] as? [String: Double],
              let x = inner["x"], let y = inner["y"], let w = inner["w"], let h = inner["h"]
        else {
            guard signInFrameFocused else { return }
            signInFrameLeft()
            fieldFrame = nil
            fieldFrameHost = nil
            fieldFocused(nil)
            return
        }
        cardFrameLeft()
        signInFrameFocused = true
        let rect = CGRect(x: x, y: y, width: w, height: h)
        let passwords = body["passwords"] as? Bool ?? true
        let name = body["name"] as? Bool ?? false
        let wide = body["wide"] as? Bool ?? true
        let code = body["code"] as? Bool ?? false
        let typed = body["typed"] as? String ?? ""
        signInFrameState = (frame, rect, passwords, name, wide, code, typed)
        signInFrameToken += 1
        let token = signInFrameToken
        built?.evaluateInSearch("window.__officeForms && window.__officeForms.frameBox()") { [weak self] at in
            MainActor.assumeIsolated {
                guard let self, self.signInFrameFocused, self.signInFrameToken == token,
                      FormRelay.sameSiteFrame(scheme: origin.protocol, host: origin.host, as: self.pageAddress)
                else { return }
                let place = at as? [String: Double]
                self.fieldFrameHost = origin.host
                self.fieldFrame = frame
                self.fieldVisit = body["visit"] as? String
                self.fieldFocused(CGRect(x: x + (place?["x"] ?? 0), y: y + (place?["y"] ?? 0), width: w, height: h),
                                  passwords: passwords, name: name, wide: wide, code: code, typed: typed)
            }
        }
    }

    /// A payment frame's word about its card box (CardRelay): where it is in
    /// the frame, or nil once the caret has left it.
    func cardFrameFocus(_ frame: WKFrameInfo, body: [String: Any]) {
        let origin = frame.securityOrigin
        let gate = CardGate.Frame(scheme: origin.protocol, host: origin.host, port: origin.port)
        guard FormRelay.cards,
              CardGate.offers(page: pageAddress, privateTab: shy, agent: agent, frame: gate,
                              extra: Store.testing ? CardGate.testPaymentOrigins : [], site: Vault.registrable)
        else { return }
        guard let inner = body["rect"] as? [String: Double], let kind = body["card"] as? String,
              let x = inner["x"], let y = inner["y"], let w = inner["w"], let h = inner["h"]
        else {
            guard cardFrameFocused else { return }
            cardFrameFocused = false
            fieldFrame = nil
            fieldFocused(nil)
            return
        }
        cardFrameFocused = true
        // The same frame, told by its origin and address (a message brings a
        // new WKFrameInfo each time).
        let same: (WKFrameInfo) -> Bool = { $0.securityOrigin.host == origin.host && $0.securityOrigin.port == origin.port
            && $0.securityOrigin.protocol == origin.protocol && $0.request.url == frame.request.url }
        cardFrames = Array((cardFrames.filter { !same($0) } + [frame]).suffix(4))
        let box = body["box"] as? Int ?? 0
        // Where the frame sits on the page, asked of the page: a frame of
        // another origin can't see it.
        built?.evaluateInSearch("window.__officeForms && window.__officeForms.frameBox()") { [weak self] at in
            MainActor.assumeIsolated {
                guard let self, self.cardFrameFocused else { return }
                let place = at as? [String: Double]
                self.fieldFrameHost = origin.host
                self.fieldFrame = frame
                // A payment frame says when the caret leaves; its box's number
                // tells one from the next.
                self.fieldVisit = "card \(origin.host) \(box)"
                self.fieldFocused(CGRect(x: x + (place?["x"] ?? 0), y: y + (place?["y"] ?? 0), width: w, height: h),
                                  passwords: false, wide: false, fill: .card(kind, box: box))
            }
        }
    }

    /// A form went out. `card`: what the page's own boxes held, or nil, and
    /// then the payment frames that had a card box are asked (in their own
    /// frame, Search's world) for theirs. Each answer is the frame's alone:
    /// a number from one frame of one origin goes with an expiry from
    /// another frame of that same origin only.
    func cardSent(_ card: [String: Any]?) {
        guard FormRelay.cards, !shy, !agent, let page = pageAddress, let host = page.host()?.lowercased() else { return }
        func strings(_ any: [String: Any]?) -> [String: String] {
            (any ?? [:]).compactMapValues { $0 as? String }.filter { $0.key == "number" || $0.key.hasPrefix("cc-") }
        }
        let own = strings(card)
        if own["number"] != nil {
            onCardSent?(self, host, own)
            return
        }
        guard let built else { return }
        let frames = cardFrames
        var found: [String: [String: String]] = [:]
        var waiting = frames.count
        guard waiting > 0 else { return }
        for frame in frames {
            let origin = frame.securityOrigin
            let key = CardGate.origin(scheme: origin.protocol, host: origin.host, port: origin.port)
            built.callAsyncJavaScript("""
                if (location.origin !== origin) return null;
                var c = window.__searchCards;
                return c && c.found ? c.found() : null;
                """, arguments: ["origin": key], in: frame, in: Web.world) { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let got = try? result.get() as? [String: Any] {
                        found[key, default: [:]].merge(strings(got)) { mine, _ in mine }
                    }
                    waiting -= 1
                    guard waiting == 0, self.pageAddress.flatMap(Tab.origin(of:)) == Tab.origin(of: page) else { return }
                    if let whole = found.values.first(where: { $0["number"] != nil }) {
                        self.onCardSent?(self, host, whole)
                    }
                }
            }
        }
    }

    /// The kinds of card box the form of the box the list hung from has,
    /// asked of `frame` (nil: the page) still on `origin`.
    func cardKinds(box: Int?, frame: WKFrameInfo?, origin: String, done: @escaping ([String]) -> Void) {
        guard let built else { done([]); return }
        built.callAsyncJavaScript("""
            if (location.origin !== origin) return [];
            var c = window.__searchCards;
            return c ? c.kinds(box) : [];
            """, arguments: ["origin": origin, "box": box.map { $0 as Any } ?? NSNull()], in: frame, in: Web.world) { result in
            done(((try? result.get()) as? [String]) ?? [])
        }
    }

    /// A card's details into the form of the box the list hung from, in
    /// `frame` (nil: the page), only if it is still on `origin`. `done`
    /// hears how many boxes took one (0 or less: none).
    func fillCard(_ values: [String: String], box: Int?, frame: WKFrameInfo?, origin: String, flash: Bool,
                  done: @escaping (Int) -> Void) {
        guard let built else { done(-1); return }
        let tint: Any = flash ? MeCard.tint : NSNull()
        built.callAsyncJavaScript("""
            if (location.origin !== origin) return -1;
            var c = window.__searchCards;
            return c ? c.fill(values, box, tint) : -1;
            """, arguments: ["origin": origin, "values": values, "box": box.map { $0 as Any } ?? NSNull(), "tint": tint],
            in: frame, in: Web.world) { result in
            done(((try? result.get()) as? Int) ?? -1)
        }
    }

    /// `wide`: clearly a sign-in's box, so accounts kept for the site's
    /// other hosts (its registrable domain) may come; otherwise only this
    /// host's own.
    /// `code`: a box for a verification code, which takes nothing of a
    /// sign-in's.
    /// `typed`: what is in a sign-in's name box so far (never a password
    /// box's), which narrows the accounts under it (`fieldTyped`).
    func fieldFocused(_ rect: CGRect?, passwords: Bool = true, name: Bool = false, wide: Bool = true, code: Bool = false,
                      typed: String = "", fill: Fill? = nil) {
        fieldTyped = rect == nil ? "" : String(typed.prefix(256))
        guard let rect else {
            onField?(self, nil, false, false, false, false, nil)
            return
        }
        let zoom = built?.pageZoom ?? 1
        onField?(self, CGRect(
            x: rect.minX * zoom, y: rect.minY * zoom,
            width: rect.width * zoom, height: rect.height * zoom
        ), passwords, name, wide, code, fill)
    }

    /// The name a sign-in that asks for it first was just sent, for the
    /// page after it: that one asks for the password alone, with no box
    /// for the name, and a password saved without its name is half a
    /// login. In memory only — never written down — for this tab alone,
    /// a few minutes, and only for the same site: a private tab's name
    /// never reaches another tab, and another site never sees it.
    private struct SignInName {
        let site: String
        let user: String
        let origin: String?
        let receivedAt = Date()
    }
    private var named: SignInName?

    func gaveName(_ user: String) {
        guard !user.isEmpty, user.count <= 256,
              let host = pageAddress?.host()?.lowercased()
        else { return }
        named = SignInName(site: Vault.registrable(host), user: user, origin: Self.origin(of: pageAddress))
    }

    /// The name sent on the step before, if it was this site's and recent.
    func givenName() -> String? {
        guard let named, Date().timeIntervalSince(named.receivedAt) < 300,
              let host = pageAddress?.host()?.lowercased(),
              Vault.registrable(host) == named.site
        else { return nil }
        return named.user
    }

    /// A name and password the page has just sent — held, not yet offered.
    /// Whether the sign-in worked is only known afterwards: a page that
    /// comes back without a password box took it, one that still has the
    /// box refused it, and only the first is worth remembering.
    private struct SentSignIn {
        let login: Login
        let appleOrigin: String?
        let updateOnly: Bool
        /// A new password with no name in its form: Apple Passwords asks
        /// for the name rather than taking the step before's.
        var asksName = false
        let submittedAt = Date()
    }
    private var sent: SentSignIn?

    func sentSignIn(user: String, password: String, updateOnly: Bool = false, newPassword: Bool = false) {
        // The host now, while the page is still the sign-in page: a moment
        // later it may be somewhere else entirely, and that is not where
        // the password belongs.
        guard let host = pageAddress?.host()?.lowercased() else { return }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        // A password page with no name on it: the name is the one the step
        // before was sent with.
        let origin = ApplePasswords.saveOrigin(for: pageAddress)
        // A name from a different origin can help with local, site-wide
        // matching, but can't choose which account to write in Apple Passwords.
        // A change with no username belongs to the current form only.
        // A previous sign-in step cannot identify the account to replace.
        // Search's own passwords keep the name the step before was sent
        // with, as before: only Apple Passwords asks for it instead.
        let requestName = newPassword && user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let name = user.isEmpty && !updateOnly ? givenName() ?? "" : user
        let appleOrigin = updateOnly || requestName || !user.isEmpty || (!name.isEmpty && named?.origin == origin)
            ? origin : nil
        let login = Login(host: bare, user: name, password: password, used: nil,
                          clear: pageAddress?.scheme?.lowercased() == "http")
        sent = SentSignIn(login: login, appleOrigin: appleOrigin, updateOnly: updateOnly, asksName: requestName)
    }

    /// A form of this page's on its way out, as the browser is asked
    /// whether it may go. The page still has its boxes filled in, so what
    /// is in them is read now (see `sent` in Forms.swift) and held like
    /// any other sign-in, to be offered only if the next page takes it.
    func formSent() {
        built?.evaluateInSearch("window.__officeForms && window.__officeForms.sent && window.__officeForms.sent()")
    }

    /// The page has moved on — a new document has loaded, or the sign-in
    /// fields have gone. If a password went out recently and there is no
    /// longer a box for it, that is a sign-in that took.
    ///
    /// A new document is judged at once. Fields that a page removed by
    /// itself are given a moment first: a sign-in built into the page closes
    /// its form the instant you press the button and puts it back if the
    /// server says no — and offering in between is offering a password that
    /// may be wrong.
    func settleSignIn(navigated: Bool = true) {
        guard let sent else { return }
        guard Date().timeIntervalSince(sent.submittedAt) < 45 else {
            self.sent = nil
            return
        }
        guard navigated else {
            let stamp = sent.submittedAt
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                // Only if nothing newer went out in the meantime.
                guard let self, self.sent?.submittedAt == stamp else { return }
                self.settleSignIn(navigated: true)
            }
            return
        }
        guard let built else { return }
        built.evaluateInSearch("!!(window.__officeForms && window.__officeForms.hasPassword())") { [weak self] still in
            MainActor.assumeIsolated {
                guard let self, self.sent?.submittedAt == sent.submittedAt else { return }
                // The box is still there: a refused sign-in, or the second
                // step of one. Kept for a moment longer, in case the page is
                // still on its way.
                if (still as? Bool) == true { return }
                self.sent = nil
                self.named = nil
                let origin = (still as? Bool) == false ? sent.appleOrigin : nil
                self.onCredentials?(self, sent.login, origin, sent.updateOnly, sent.asksName)
            }
        }
    }

    /// Puts a remembered name and password where a person would have typed
    /// them. Nothing is echoed back and nothing is written down here.
    /// `done`, when given, hears back `false` for the one case worth saying
    /// something about: the sign-in fields that were there a moment ago,
    /// when this was offered, are gone by the time it actually runs.
    /// With `onlyOn`, the page checks for itself, when the script runs, that
    /// it is still that origin, port and all: a document that changed after the
    /// last check on this side gets nothing.
    func fill(user: String, password: String, apple: Bool = false, onlyOn page: URL? = nil,
              in frame: WKFrameInfo? = nil, done: ((Bool) -> Void)? = nil) {
        callForms("fill(user, password, apple)", ["user": user, "password": password, "apple": apple],
                  in: frame, onlyOn: page, done: done)
    }

    func fillGeneratedPassword(_ password: String, field: String, onlyOn page: URL, done: @escaping (Bool) -> Void) {
        callForms("generate(field, password)", ["field": field, "password": password], onlyOn: page, done: done)
    }

    /// A verification code, into the box it was offered under, on that page
    /// alone (see `fill`).
    func fillCode(_ code: String, onlyOn page: URL, in frame: WKFrameInfo? = nil, done: ((Bool) -> Void)? = nil) {
        callForms("code(code)", ["code": code], in: frame, onlyOn: page, done: done)
    }

    /// A first step's name alone, picked from the accounts under its box.
    func fillName(_ user: String, in frame: WKFrameInfo? = nil, done: ((Bool) -> Void)? = nil) {
        callForms("name(user)", ["user": user], in: frame, onlyOn: nil, done: done)
    }

    /// One of the page script's calls, its values handed over as arguments,
    /// never written into the source. With a page or child frame, the script
    /// first checks it is still that origin — scheme, host and port, as
    /// `fillContact` does; a page or frame that can't be checked gets nothing.
    private func callForms(_ call: String, _ values: [String: Any], in frame: WKFrameInfo? = nil,
                           onlyOn page: URL?, done: ((Bool) -> Void)?) {
        var origin = ""
        if let frame, !frame.isMainFrame {
            let frameOrigin = frame.securityOrigin
            guard !frameOrigin.host.isEmpty else { done?(false); return }
            origin = CardGate.origin(scheme: frameOrigin.protocol, host: frameOrigin.host, port: frameOrigin.port)
        } else if let page {
            guard let known = Self.origin(of: page) else { done?(false); return }
            origin = known
        }
        let arguments = values.merging(["origin": origin]) { own, _ in own }
        web.callInSearch("""
            if (origin && location.origin !== origin) return false;
            return !!(window.__officeForms && window.__officeForms.\(call));
            """, arguments: arguments, in: frame) { done?(($0 as? Bool) ?? false) }
    }

    /// Your card's details, picked from under a box for one, into the
    /// boxes of its form: `fields` by kind, as autocomplete names them.
    /// `done` hears whether any box took one. `alone`: the box with the
    /// caret only, not the rest of its form. `box`: the page's number for
    /// the box the list hung from. `onlyOn`: the page the list was made
    /// for, whose origin, port and all, the page has to still be. `flash`:
    /// the boxes it fills flash in the accent colour (MeCard.tint).
    func fillContact(_ fields: [String: String], alone: Bool = false, box: Int? = nil, onlyOn page: URL? = nil,
                     flash: Bool = false, done: ((Bool) -> Void)? = nil) {
        var origin = ""
        if let page {
            guard let known = Self.origin(of: page) else { done?(false); return }
            origin = known
        }
        let tint: Any = flash ? MeCard.tint : NSNull()
        web.callInSearch("""
            if (origin && location.origin !== origin) return false;
            return !!(window.__officeForms && window.__officeForms.contact(card, alone, box, tint) > 0);
            """, arguments: ["origin": origin, "card": fields, "alone": alone, "box": box.map { $0 as Any } ?? NSNull(), "tint": tint]) {
            done?(($0 as? Bool) ?? false)
        }
    }

    /// A page's origin as the page itself gives it (location.origin):
    /// scheme and host, and the port only when it isn't the scheme's own.
    nonisolated static func origin(of url: URL?) -> String? {
        WebOrigin.origin(of: url)
    }

    func picked(_ veil: Veil) {
        onPick?(self, veil)
    }

    func shaped(_ veil: Veil) {
        onShape?(self, veil)
    }

    /// Show one hidden thing while the pointer rests on its row in the list.
    func peek(_ selector: String, keeping css: String) {
        web.evaluateInSearch(
            "window.__officeVeil && window.__officeVeil.peek(`\(escape(css))`, `\(escape(selector))`)"
        )
    }

    func unpeek(_ css: String) {
        web.evaluateInSearch("window.__officeVeil && window.__officeVeil.unpeek(`\(escape(css))`)")
    }

    private func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
    }
    func pickingEnded() { onPickEnd?(self) }
    func pickingFailed(_ reason: String) { onPickTrouble?(self, reason) }

    /// Called from the page at most ten times a second during scrolling.
    func scrolled(to y: Double, of ceiling: Double, screens: Double? = nil) {
        if let screens { measured(screens: screens) }
        // In hundredths, and only when that changes, so a small movement
        // doesn't redraw the fill.
        let fraction = ceiling > 0 ? (min(1, max(0, y / ceiling)) * 100).rounded() / 100 : 0
        if fraction != reading { reading = fraction }
    }

    /// How many screens tall the page is, for the tab switcher.
    func measured(screens: Double) {
        self.screens = (max(1, screens) * 10).rounded() / 10
    }

    func go(to url: URL) {
        navigate(to: url, recording: true)
    }

    private func navigate(to url: URL, recording: Bool) {
        let previous = showsMarkdown ? address : nil
        guard leaveMarkdown() else { return }
        if recording {
            markdownForward = []
            if let previous, previous != url { markdownBack.append(previous) }
        }
        // You going somewhere: a certificate cancelled on the page before
        // may be asked for again (ClientCertificates.swift). Not the page
        // going somewhere by itself, which could ask on and on.
        (delegate as? Browser)?.prompts.certificateDeclined.remove(id)
        if let own = InternalPage(url: url) {
            show(own)
            return
        }
        // Out of one of Search's own pages, onto the web: Back comes back.
        if let page {
            behind = page
            self.page = nil
            trail = []
            ahead = []
            icon = nil
        }
        // Judged by the page it shows, not by how it was made: a tab an
        // extension's page opened with window.open is built from that
        // extension's configuration too. A tab with no page yet was just
        // built for where it is going, so it goes there.
        if let onCross, let here = built?.url ?? address,
           Browser.extensionHost(of: here) != Browser.extensionHost(of: url) {
            onCross(self, url)
            return
        }
        // A sleeping tab sent to a new address gets its web view here, not in
        // wake(), so it needs the same check. An extension does this when it
        // moves its sleeping pin to another of its own pages.
        if asleep { useExtensionConfiguration(for: url) }
        // Set straight away rather than waiting for the observer: the tab has to
        // stop being blank in the same frame the field disappears, or the empty
        // state flashes back for an instant on its way out.
        address = url
        held = nil
        title = ""
        failure = nil
        reading = 0
        reader = false
        typing = false
        immersed = false
        draft = ""
        // Sent somewhere new, a sleeping tab is simply awake again — with
        // nothing of where it was before to bring back.
        pending = nil
        memory = nil
        picture = nil
        cover = nil
        adoptIcon()
        loadGeneration &+= 1
        if openMarkdown(url) { return }
        // Not before Shield's list is ready, at launch (see Shield.whenReady).
        let token = loadGeneration
        whenExternalReady(for: url, token: token) { tab in
            // After the session cookies of the last run, while they are
            // still being set back at launch (#1953), and Shield's list:
            // both waited for at once, the load after the later of them.
            var left = 2
            let ready: @MainActor () -> Void = { [weak tab] in
                left -= 1
                guard left == 0 else { return }
                guard let tab, tab.loadGeneration == token else { return }
                // Out of sight, in its turn (LoadTurns).
                let view = tab.web
                view.inTurn { [weak tab, weak view] in
                    guard let tab, let view, tab.loadGeneration == token, tab.built === view else { return false }
                    view.open(url)
                    // Back, from a page that came out of one of Search's own, goes there.
                    tab.steps()
                    return true
                }
            }
            SharedSignIns.beforeLoad(in: tab.store) { ready() }
            tab.services.web.shield.whenReady { ready() }
        }
    }

    private var waitingForExternal: UInt64?

    /// At launch a page may need an extension's bridge from its first script.
    private func whenExternalReady(for url: URL, token: UInt64, _ load: @escaping (Tab) -> Void) {
        guard #available(macOS 15.4, *), !shy || carriesExtensions else { return load(self) }
        let extensions = extensionOwner
        let ids = extensions.pendingExternalIDs(for: url)
        guard !ids.isEmpty else { return load(self) }
        waitingForExternal = token
        extensions.whenLoaded(ids: ids, within: Extensions.externalStartupLimit) { [weak self] in
            guard let self, self.loadGeneration == token else { return }
            self.waitingForExternal = nil
            // The stage may already have made the view. Give its first
            // document the listings now, including when restoring its history.
            self.arm(hiding: self.veils, to: url)
            load(self)
        }
    }

    /// Brought back from the last session: everything the row needs to draw it,
    /// and nothing fetched.
    /// Given `state`, a closed tab's keepsake, the view built to wake it
    /// opens with that history, as a tab that slept does.
    func restore(url: URL, title: String, name: String? = nil, state: Any? = nil) {
        // Mirroring another window can restore a tab whose WebKit view is
        // nil. A native draft is still a live document.
        guard markdown?.isDirty != true else { return }
        clearMarkdownHistory()
        if showsMarkdown {
            _ = leaveMarkdown()
            loadGeneration &+= 1
        }
        if let own = InternalPage(url: url) {
            self.name = name
            show(own)
            return
        }
        address = url
        self.title = title
        self.name = name
        pending = url
        restored = true
        memory = state
        adoptIcon()
    }

    /// A pin at rest on the page it was pinned at: closed with ⌘W, not yet
    /// opened since launch, or put to sleep there. Its row says the pin's
    /// own title (pinTitle), and the page's while it shows the page.
    var atPinnedPage: Bool {
        guard pin != nil, asleep, let home, let address else { return false }
        return Browser.samePage(home, address)
    }

    /// True for a tab that has a place and an address but is holding no page —
    /// brought back from the last session, or put down with ⌘W while pinned.
    var asleep: Bool { pending != nil }

    /// Where a grouped tab was when its page was put away (Browser.putAway):
    /// gone back to and still there, Close Tab closes it for real.
    var putAwayAt: URL?

    /// The brief moon after a successful manual sleep.
    @Published private var sleepConfirmation: UUID?
    var showsSleepMoon: Bool { sleepConfirmation != nil }

    /// ⌘W on a pinned tab. The letter keeps its place in the row and the
    /// address is remembered; everything the page was holding is let go, so a
    /// pin you are not reading costs a line in a file and nothing else.
    /// Given `home`, it is put down there instead of where it was: Arc's pin
    /// that goes back to its pinned page once closed (see Preferences.pinsGoHome).
    ///
    /// Given `websiteConfiguration`, the tab uses it for its next web view.
    /// Browser.close passes it when the tab was on an extension's page and
    /// `home` is a website (see there).
    func rest(at home: URL? = nil, websiteConfiguration: WKWebViewConfiguration? = nil) {
        guard let url = home ?? address else {
            // On one of Search's own pages there is no page to let go of,
            // but the pin is still put away in its folded folder (#1603).
            if page != nil {
                tucked = true
                keptInViewChanged()
            }
            return
        }
        guard leaveMarkdown() else { return }
        clearMarkdownHistory()
        // The title was the page it is leaving; the host stands in until the
        // pinned page is woken and names itself.
        if let home, address != home {
            address = home
            title = home.host ?? ""
        }
        pending = url
        restored = false
        tucked = true
        keptInViewChanged()
        memory = nil
        picture = nil
        reading = 0
        stale = false
        pull = nil
        // Loading about:blank here looked like letting the page go, and
        // wasn't: WebKit keeps the document it just left in the back-forward
        // cache — alive, suspended, and still counted by its own origin as an
        // open tab. Coming back then started a second x.com beside a first
        // that would never answer, and the second waited for it until you
        // gave up and reloaded by hand. Only tearing the view down ends the
        // page; the next wake() builds a fresh one, and a fresh one boots.
        discard(closing: true)
        if let websiteConfiguration { configuration = websiteConfiguration }
    }

    /// Nobody has looked at this page for a while. Its view goes, as with a
    /// pin put down by hand, but its history and a picture of it stay: the
    /// view built to wake it opens the same page, at the same place, with
    /// Back still going back. What was typed and not sent is the one thing
    /// that can't come back, which is why the browser asks `unsaved` first.
    func sleep(picture: Data?, showingConfirmation: Bool = false) {
        guard markdown == nil else { return }
        guard let url = address, let built else { return }
        memory = built.interactionState
        // A private tab's stays in memory: nothing of one is written down.
        self.picture = picture.map { KeptPicture($0, inMemory: shy) }
        pending = url
        restored = false
        stale = false
        pull = nil
        discard()
        if showingConfirmation {
            let confirmation = UUID()
            sleepConfirmation = confirmation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                guard let self, self.sleepConfirmation == confirmation else { return }
                self.sleepConfirmation = nil
            }
        }
    }

    /// A page moved to another space must use that space's cookies. WebKit
    /// binds the store when the view is made, so keep its restorable state
    /// and build the view again with the destination's store. `includingBench`:
    /// a page a test or agent opened follows too, for a space's sign-ins
    /// changing; every other move leaves it where it is.
    func rehome(in space: UUID, includingBench: Bool = false) {
        guard !shy, includingBench || !bench, store !== Spaces.store(for: space) else { return }
        // Pictures of the page under the sign-ins it leaves, and a word that
        // its page is in another window (Twins.takeLivePage): neither is so
        // here, whether it had a view or was asleep.
        picture = nil
        cover = nil
        away = false
        // Nor the session storage and inner scroll kept as it fell asleep:
        // they are the old space's, and its sign-ins can live in them.
        sleepingSession = nil
        sleepingPlace = nil
        if let built {
            memory = built.isLoading ? nil : built.interactionState
            pending = address ?? built.url
            discard()
        }
        configuration = services.configuration(space: space)
    }

    /// Settings › Videos wait for a click, changed: the page's next view
    /// is made the new way. One already made keeps what it was made with —
    /// WebKit fixes it then — and its next page follows through its own
    /// autoplay policy (see Autoplay.apply).
    func playbackChanged() {
        // One not made yet is made with what Settings says then.
        made?.mediaTypesRequiringUserActionForPlayback = Web.playback
    }

    /// A document without hand-edited fields (including a PDF or image) has nothing to ask.
    func unsaved(_ done: @escaping (Bool) -> Void) {
        if let markdown { done(markdown.isDirty) } else { PageDrafts.unsaved(in: built, done) }
    }

    /// The page as it looks right now, compressed. Drawn by the page's own
    /// process, so a view that is off screen — every tab but the one you are
    /// on — can still be pictured. Nil when there is nothing to draw.
    ///
    /// Kept at the screen's pixels, and saying so: two to a point on a
    /// Retina screen. A JPEG that didn't was read back as twice the page in
    /// points, and a layout that asked the picture for its own size drew it
    /// at twice the page, cropped to its top left, while the tab woke (#781).
    func snapshot(_ done: @escaping (Data?) -> Void) {
        guard let built else { return done(nil) }
        built.takeSnapshot(with: nil) { image, _ in
            guard let image, image.size.width > 0,
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return done(nil)
            }
            let scale = CGFloat(cg.width) / image.size.width
            DispatchQueue.global(qos: .utility).async {
                let data = Tab.jpeg(cg, scale: scale)
                DispatchQueue.main.async { done(data) }
            }
        }
    }

    /// A small picture of the page for the tab switcher. A sleeping tab's
    /// comes from the picture kept for waking it; a tab brought back from
    /// last time and not opened yet has none, rather than a page built for it.
    func preview(width: CGFloat, _ done: @escaping (NSImage?) -> Void) {
        if let picture {
            DispatchQueue.global(qos: .userInitiated).async {
                let source = picture.bytes.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
                let options = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(width * 2)
                ] as CFDictionary
                let thumbnail = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
                DispatchQueue.main.async {
                    let image = thumbnail.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
                    done(image)
                }
            }
            return
        }
        guard let built else { return done(nil) }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(width))
        built.takeSnapshot(with: configuration) { image, _ in done(image) }
    }

    /// `scale`: pixels to a point, written as the picture's density (72 a
    /// point), which is what NSImage reads its size from.
    nonisolated private static func jpeg(_ image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        let dpi = 72 * (scale > 0 ? scale : 1)
        CGImageDestinationAddImage(out, image, [
            kCGImageDestinationLossyCompressionQuality: 0.55,
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    /// What the store page's own button should say: added, on its way, or
    /// free to add.
    func tellStore(installed: [String], busy: [String]) {
        guard let built,
              let data = try? JSONSerialization.data(withJSONObject: ["installed": installed, "busy": busy]),
              let json = String(data: data, encoding: .utf8)
        else { return }
        built.evaluateInSearch("window.__officeStore && window.__officeStore.state(\(json))")
    }

    /// The picture comes off the moment there is something better under it
    /// — the page, painted — or you reach for the page yourself.
    func uncover(after delay: TimeInterval = 0) {
        guard let shown = cover else { return }
        guard delay > 0 else {
            cover = nil
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.cover === shown else { return }
            self.cover = nil
        }
    }

    /// The page as it was when its video went out to the floating window,
    /// over it while it lands (see Browser.land).
    func cover(with picture: NSImage) {
        cover = picture
    }

    /// That picture off, if it is still the one up.
    func uncover(_ picture: NSImage) {
        guard cover === picture else { return }
        cover = nil
    }

    /// Set when WebKit said the page's process went away while nobody was
    /// looking at the tab. Coming back to it loads the page again rather
    /// than showing the white that is left.
    var stale = false

    /// How often this page's process has died lately (see CrashCount).
    private var crashes = CrashCount()

    /// Set while the failure up is the one recoverFromCrash gave up with:
    /// there is no process behind the page, so Try again asks for the
    /// address back rather than reloading what isn't there (see reload).
    private var dead = false

    /// The process behind this page just died while it was the one on
    /// screen. `reload()`/`reloadFromOrigin()` lean on state the dead
    /// process was keeping — asking for the address back instead is the
    /// same trick `revive()` and the hollow branch of `reload()` already
    /// use, and the one that doesn't depend on anything the crash took with
    /// it. Tried twice: right after a process dies, WebKit doesn't always
    /// accept the very next load, which is what a reload that looks like it
    /// did nothing actually was.
    ///
    /// Not for ever, though. A page that takes its process down as it loads
    /// — too much memory, a WebKit crash, a call WebKit ends the process for
    /// (see ExtensionShims' `__searchCall`) — came straight back to die
    /// again, and the tab reloaded itself until Search was quit. Past the
    /// side panel's rule, the page says so and waits for Try again.
    /// Answers whether the page was asked for again.
    @discardableResult
    func recoverFromCrash(_ end: PageEnd = .unknown, at now: Date = Date()) -> Bool {
        guard let address else { return false }
        guard crashes.another(at: now) else {
            failure = end.message
            dead = true
            return false
        }
        failure = nil
        loadAndVerify(address)
        return true
    }

    private var loadGeneration: UInt64 = 0

    /// `web.load`, checked a moment later rather than trusted outright: a
    /// load handed to WebKit right after a process just died, or as the
    /// very first thing a freshly-built view is asked to do, doesn't always
    /// take — no error, no navigation, just a view that goes on sitting on
    /// about:blank with nothing left to say so. Still there, or still
    /// answering for a process that's already gone, is asked once more.
    private func loadAndVerify(_ url: URL, state: Any? = nil, waking: Bool = false) {
        loadGeneration &+= 1
        let token = loadGeneration
        let view = web
        let load: (Tab) -> Void = { [weak view] tab in
            // Not before Shield's list is ready, at launch (see Shield.whenReady).
            tab.services.web.shield.whenReady { [weak tab] in
                guard let view else { return }
                tab?.continueLoadAndVerify(url, state: state, view: view, token: token, waited: false)
            }
        }
        // Waking, its sign-ins first: session cookies lost with a network
        // process that ended while it slept come back (idea 1518). Any
        // load also waits, a second at most, while those of the last run
        // are still being set back at launch (#1953); at once otherwise.
        let store = view.configuration.websiteDataStore
        if waking {
            whenExternalReady(for: url, token: token) { tab in
                SharedSignIns.beforeLoad(in: store) { [weak tab] in tab.map(load) }
            }
        } else {
            SharedSignIns.beforeLoad(in: store) { [weak self] in self.map(load) }
        }
    }

    private func continueLoadAndVerify(_ url: URL, state: Any?, view: PageView, token: UInt64, waited: Bool) {
        guard loadGeneration == token, built === view else { return }
        // Wait for the stage to take the view back before loading into it. A
        // page loaded while its view is off any window boots as a hidden tab,
        // and a site that holds everything until it is shown — x.com does,
        // right down to making no request at all — can then miss being shown a
        // moment later and sit on its placeholder for good. Coming back to a
        // pinned tab after ⌘W is exactly that: select() asks for the view back
        // and wakes the page in the same breath, one synchronous step ahead of
        // SwiftUI actually putting the view on screen. Bounded at about a
        // second, so a wake with no stage waiting for it still loads rather
        // than hanging on one that will never come.
        //
        // The view says when it has a window (see PageView.whenInWindow)
        // rather than being asked every 20 ms: asked, a tab woken by ⌘1–⌘9
        // started loading up to a timer's tick after the stage was ready for
        // it, and a tick that a busy main thread put off made it later.
        if view.window == nil, !waited {
            view.whenInWindow(within: 1) { [weak self, weak view] in
                guard let self, let view else { return }
                self.continueLoadAndVerify(url, state: state, view: view, token: token, waited: true)
            }
            return
        }
        // Out of sight, in its turn (LoadTurns): the check after it too,
        // timed from when it was asked for.
        view.inTurn { [weak self, weak view] in
            guard let self, let view, self.loadGeneration == token, self.built === view else { return false }
            // A tab that slept has its own history to go back to — the page, its
            // back list and its scroll position, in one. Anything else starts
            // from the address. A file does too: its history comes back without
            // the folder it may read, and showed nothing.
            if let state, !url.isFileURL {
                view.interactionState = state
            } else {
                view.open(url)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak view] in
                // A page that has said why it isn't there (recoverFromCrash gave
                // up, or it never arrived) isn't asked for again behind that.
                guard let self, let view, self.loadGeneration == token, self.built === view, self.failure == nil else { return }
                guard self.built?.url?.absoluteString != "about:blank" else {
                    view.open(url)
                    return
                }
                view.evaluateJavaScript("document.readyState") { [weak self, weak view] _, error in
                    MainActor.assumeIsolated {
                        guard let self, let view, self.loadGeneration == token, self.built === view, self.failure == nil,
                              let error = error as NSError? else { return }
                        guard error.domain == WKErrorDomain,
                              error.code == WKError.webContentProcessTerminated.rawValue
                        else { return }
                        view.open(url)
                    }
                }
            }
            return true
        }
    }

    /// Coming back to a tab. A page whose process was taken away out of sight
    /// — memory pressure, a long sleep — comes back as a white rectangle, and
    /// WebKit does not always say so for a view that was out of its window.
    /// Asked anything at all, the page answers with one particular error, and
    /// the answer to that is to load it again.
    func revive() {
        guard !showsMarkdown else { return }
        guard waitingForExternal != loadGeneration else { return }
        if stale {
            stale = false
            recoverFromCrash()
            return
        }
        guard isWeb, pending == nil, !loading, failure == nil else { return }
        // A view with no document behind an address: whatever emptied it, the
        // address is what to show, and reload alone would have nothing to do.
        if hollow, let address {
            loadGeneration &+= 1
            let token = loadGeneration, view = web
            view.inTurn { [weak self, weak view] in
                guard let self, let view, self.loadGeneration == token, self.built === view else { return false }
                view.open(address)
                return true
            }
            return
        }
        guard let built else { return }
        let view = built
        let token = loadGeneration
        view.evaluateJavaScript("document.readyState") { [weak self, weak view] _, error in
            MainActor.assumeIsolated {
                guard let self, let view, self.loadGeneration == token, self.built === view,
                      let error = error as NSError? else { return }
                guard error.domain == WKErrorDomain,
                      error.code == WKError.webContentProcessTerminated.rawValue
                else { return }
                self.recoverFromCrash()
            }
        }
    }

    /// WebKit only loads an extension's page (chrome-extension://…) in a web
    /// view created with that extension's configuration. In any other web
    /// view the page stays blank.
    ///
    /// A sleeping pin can have the wrong configuration for its address:
    /// - After a restart, the pin is created before the extensions have
    ///   loaded, so it gets the normal website configuration.
    /// - A pin that was on a website has the website configuration. ⌘W sends
    ///   it back to its pinned address, which can be an extension's page.
    ///
    /// So before a sleeping tab gets its web view, switch to the extension's
    /// configuration if `url` is an extension's page. Only call this for a
    /// sleeping tab: a popup must keep the configuration WebKit gave it.
    ///
    /// The opposite case, an extension's configuration on a tab that goes to
    /// sleep at a website, is handled in Browser.close.
    private func useExtensionConfiguration(for url: URL) {
        if built == nil, #available(macOS 15.4, *), let extensionConfiguration = Browser.extensionConfiguration(for: url, profileID: extensionOwner.profile) {
            configuration = extensionConfiguration
        }
    }

    /// Opened for the first time since the app started, or coming back from
    /// ⌘W while pinned. Answers whether there was anything to wake — the
    /// caller's own `revive()`, right after this, is for a tab that went
    /// quiet a different way, and firing it too here raced this very load
    /// with a second one of its own for the same address.
    @discardableResult
    func wake() -> Bool {
        // One of Search's own pages, put away with ⌘W, had nothing to wake:
        // opened again, it is out of its folded folder all the same.
        if tucked, pending == nil {
            tucked = false
            keptInViewChanged()
        }
        guard let url = pending else { return false }
        if markdown != nil {
            pending = nil
            return true
        }
        useExtensionConfiguration(for: url)
        pending = nil
        away = false
        failure = nil
        reading = 0
        reader = false
        typing = false
        immersed = false
        let state = memory
        memory = nil
        if let data = picture?.bytes, let image = NSImage(data: data) {
            cover = image
            // Whatever happens to the page, the picture doesn't outstay it.
            uncover(after: 4)
        }
        picture = nil
        if openMarkdown(url) { return true }
        loadAndVerify(url, state: state, waking: true)
        return true
    }

    /// A tab opened by a link is not blank, even though WebKit hasn't started
    /// loading it yet. Saying so now keeps the empty state from flashing up in
    /// the frame between the tab appearing and the page committing.
    func setAddressOptimistically(_ url: URL) {
        address = url
        failure = nil
        adoptIcon()
    }

    /// A new tab again: where it was going turned out to be a file, not a
    /// page, and an address kept for it downloads the file once more
    /// whenever the tab is opened (see Browser.dropEmpty).
    func forget() {
        address = nil
        icon = nil
    }

    /// `looked`: false for a time that was no look, as a session keeps for
    /// a pin never looked at.
    func touch(at when: Date = Date(), looked: Bool = true) {
        touched = when
        if looked { self.looked = true }
    }

    /// True when the web view holds nothing — never loaded, or emptied —
    /// while the tab still names a page. The white page, in other words.
    var hollow: Bool {
        if showsMarkdown { return false }
        guard let built else { return address != nil }
        guard let there = built.url else { return address != nil }
        return there.absoluteString == "about:blank" && pending == nil && address != nil
    }

    /// A view that has lost its document is given the address back instead:
    /// there is nothing else for it to reload.
    func reload(fromOrigin: Bool = false) {
        if let address, showsMarkdown || canOpenMarkdown(address) {
            navigate(to: address, recording: false)
            return
        }
        // Developer Mode's cache turned off for the site (DevMode.swift).
        let fromOrigin = fromOrigin || services.web.dev().skipsCache(pageAddress)
        (delegate as? Browser)?.prompts.certificateDeclined.remove(id)
        // Search's own pages are drawn from what is there now, always.
        guard page == nil else { return }
        // A pin put down with ⌘W has no view left to reload; waking it is
        // the reload.
        guard !wake(), waitingForExternal != loadGeneration else { return }
        reader = false
        // A page whose process has stopped answering: a reload is one more
        // message it never reads, and only quitting Search brought YouTube
        // back (#2419). Its process is ended, as Safari's Reload does on a
        // page that isn't responding, and the page loads in a new one.
        if let built, let again = address ?? built.url, Web.endIfHung(built, responsive: Web.responsiveInTest) {
            failure = nil
            loadAndVerify(again)
            return
        }
        // Try again where it failed, not the page underneath (idea 1080).
        // The failure stays up until that load arrives or fails again.
        if let failedAt, failure != nil, built != nil {
            loadGeneration &+= 1
            web.open(failedAt)
            return
        }
        // Try again on a page that kept crashing: its process is gone, so
        // the address, checked as recoverFromCrash checks it.
        if dead, let address {
            failure = nil
            loadAndVerify(address)
            return
        }
        // A file is read again with the folder it may read (see open).
        // Out of sight, in its turn (LoadTurns).
        loadGeneration &+= 1
        let token = loadGeneration, view = web, again = address.flatMap { hollow || $0.isFileURL ? $0 : nil }
        view.inTurn { [weak self, weak view] in
            guard let self, let view, self.loadGeneration == token, self.built === view else { return false }
            if let again {
                view.open(again)
            } else if fromOrigin {
                view.reloadFromOrigin()
            } else {
                view.reload()
            }
            return true
        }
    }
    var siteDataReloadAddress: URL? {
        guard page == nil, pending == nil, built != nil, let shown = restAddress,
              failure != nil || address == shown else { return nil }
        return shown
    }

    func clearSiteAndReload() {
        guard let address = siteDataReloadAddress, let site = SiteDataReload.site(at: address), let web = built else { return }
        let token = loadGeneration
        let store = web.configuration.websiteDataStore
        SiteDataReload.run(site: site, in: store, over: web, stillThere: { [weak self, weak web] in
            guard let self, let web else { return false }
            return self.built === web && self.loadGeneration == token && self.siteDataReloadAddress == address
        }, reload: { [weak self] in
            self?.reload(fromOrigin: true)
        })
    }

    func stop() {
        loadGeneration &+= 1
        if showsMarkdown {
            if loading { loading = false; failure = "Opening the document was cancelled." }
            return
        }
        web.stopLoading()
        if dnsRetryMade { dnsRetry.stopped() }
    }

    /// WebKit has no entry on this side. Reopen the page across a native
    /// boundary, keeping the other direction available only after a confirmed move.
    private func stepMarkdownHistory(back: Bool) -> Bool {
        guard let next = back ? markdownBack.last : markdownForward.last else { return false }
        let visited = historyEndingHere(back: !back)
        guard leaveMarkdown() else { return true }
        if back {
            markdownBack.removeLast()
            markdownForward += visited
        } else {
            markdownForward.removeLast()
            markdownBack += visited
        }
        discard()
        committed = nil
        navigate(to: next, recording: false)
        steps()
        return true
    }
    /// Straight through, every time. A page that has to be fetched again is
    /// fetched again — nothing is kept behind to make that look otherwise.
    func back() {
        if let page {
            guard let last = trail.popLast() else { return }
            ahead.append(page)
            self.page = last
            title = last.title
            adoptIcon()
            steps()
            return
        }
        // Back from a load that failed: the page it left, still underneath,
        // with its own address — as Safari's error page steps back to it.
        if failedAt != nil, failure != nil, let there = committed {
            failure = nil
            address = there
            return
        }
        if built?.canGoBack != true, stepMarkdownHistory(back: true) { return }
        // At the first web page after one of Search's own: back to it.
        if let behind, built?.canGoBack != true {
            show(behind, stepping: false)
            return
        }
        guard !showsMarkdown else { return }
        loadGeneration &+= 1
        web.goBack()
    }
    func forward() {
        if built?.canGoForward != true, stepMarkdownHistory(back: false) { return }
        guard !showsMarkdown else { return }
        if let page {
            guard let next = ahead.popLast() else { return }
            trail.append(page)
            self.page = next
            title = next.title
            adoptIcon()
            steps()
            return
        }
        loadGeneration &+= 1
        web.goForward()
    }
    /// Every page that way, nearest first, for the list a held Back or
    /// Forward shows: the web pages WebKit keeps. Nothing for a tab whose
    /// page was never built, or one showing a page of Search's own, whose
    /// steps are kept apart (`trail`, `ahead`).
    func pages(back: Bool) -> [WKBackForwardListItem] {
        guard let built, page == nil else { return [] }
        return back ? built.backForwardList.backList.reversed() : built.backForwardList.forwardList
    }
    /// The URL one step back or forward would reach, for opening that page in
    /// a new tab instead of navigating this one (#1924).
    func stepURL(back: Bool) -> URL? {
        guard page == nil else { return nil }
        if back, failedAt != nil, failure != nil, let committed { return committed }
        return back ? built?.backForwardList.backItem?.url ?? markdownBack.last
                    : built?.backForwardList.forwardItem?.url ?? markdownForward.last
    }
    /// Straight to a page several steps away, as one step.
    func go(to item: WKBackForwardListItem) {
        (delegate as? Browser)?.prompts.certificateDeclined.remove(id)
        loadGeneration &+= 1
        web.go(to: item)
    }

    /// Called when the tab is thrown away. Without it the view keeps running
    /// whatever the page left behind — timers, video, sockets.
    func close() {
        (delegate as? Browser)?.tabSwitcher.forget(id)
        sleepingSession = nil
        sleepingPlace = nil
        printCancellations = nil
        // Background operations (removing a space, retiring a window) can
        // reach teardown without going through Close Tab or windowShouldClose.
        // Move the actual draft, even if its file no longer exists.
        if let markdown, markdown.isDirty, let owner = delegate as? Browser {
            let editor = markdownEditor, wasPrivate = shy
            DispatchQueue.main.async {
                let browser = owner.retired ? owner.windows.regularWindow(profile: owner.profileID, foreground: true) : owner
                browser.keepMarkdown(markdown, editor: editor, shy: wasPrivate)
            }
        }
        if showsMarkdown { showsMarkdown = false; markdown = nil; markdownEditor = nil }
        clearMarkdownHistory()
        (delegate as? Browser)?.forgetSettings(for: id)
        (delegate as? Browser)?.spaceMotion.rowKeys[id] = nil
        TidyTitles.closed(self)
        onZoom = nil
        onLink = nil
        onPick = nil
        onShape = nil
        onPickEnd = nil
        onSignIn = nil
        onField = nil
        onCredentials = nil
        // A peek or a small window put away: gone for the extensions too.
        if #available(macOS 15.4, *) { extensionOwner.closedAside(self) }
        discard(closing: true)
        // The last private tab gone, in every window: what its pages wore
        // goes with it.
        guard shy else { return }
        services.forgetPrivateIcons(after: self)
    }

    /// The page's sound started or stopped. Stopped, after it had played,
    /// one timer counts down; started again, or the page gone, it is dropped.
    private func heard(_ on: Bool) {
        let was = noisy
        noisy = on
        if on || was { lastHeard = Date() }
        // Playing again, from the player or from the page: nothing paused,
        // and nothing left suspended.
        if on {
            stilled = false
            if suspended {
                suspended = false
                built?.setAllMediaPlaybackSuspended(false) {}
            }
        }
        quiet?.invalidate()
        quiet = nil
        if on { services.web.mediaKeys().played(self); fullPace(true) }
        guard was, !on else { return }
        // The tab that kept the keys while Search was in front gives them
        // up: this one is paused last now (see MediaKeys.swift).
        services.web.mediaKeys().paused(self)?.handBack()
        quiet = Timer.scheduledTimer(withTimeInterval: MediaKeys.wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hush() }
        }
    }

    /// The page is going: its count and its frames with it, and what the
    /// player paused on it.
    func leaving() {
        quiet?.invalidate()
        quiet = nil
        media.forget()
        handPause()
    }

    /// The player's pause (Player.swift): what plays is paused and
    /// remembered, in each frame that played and then in the page, and once
    /// the page has done that, WebKit suspends what a script can't reach — a
    /// player in a shadow root, one never put in the page — to be resumed by
    /// the player's play.
    func still() {
        guard noisy, let built else { return }
        stilled = true
        Store.interacted(with: built)
        for frame in media.frames {
            built.evaluateJavaScript(Player.still, in: frame, in: Web.world) { _ in }
        }
        built.evaluateJavaScript(Player.still, in: nil, in: Web.world) { [weak self] _ in
            // Played again or gone in the meantime: nothing to suspend.
            guard let self, self.built === built, self.stilled, !self.suspended else { return }
            self.suspended = true
            built.setAllMediaPlaybackSuspended(true) {}
        }
    }

    /// The player's play: what its pause stopped, playing again — WebKit's
    /// suspension lifted first, which resumes only what was still playing
    /// when it began, then what the script paused.
    func playAgain() {
        guard stilled, let built else { return }
        Store.interacted(with: built)
        if suspended {
            suspended = false
            built.setAllMediaPlaybackSuspended(false) {}
        }
        for frame in media.frames {
            built.evaluateJavaScript(Player.again, in: frame, in: Web.world) { _ in }
        }
        built.evaluateJavaScript(Player.again, in: nil, in: Web.world) { _ in }
    }

    /// The player's pause given up — put away with its cross, the tab gone
    /// to, its page leaving: what WebKit suspended is paused as by the
    /// page's own button, and the suspension lifted, so the page plays and
    /// pauses as it would and the next page starts with nothing held.
    func handPause() {
        stilled = false
        guard suspended else { return }
        suspended = false
        guard let built else { return }
        // Paused while suspended, a player stays paused once it is lifted.
        // Sent one after the other, they reach the page in that order.
        built.pauseAllMediaPlayback {}
        built.setAllMediaPlaybackSuspended(false) {}
    }

    /// A page in picture in picture or on a call stays awake with its window
    /// covered: out of App Nap, and with WebKit's occlusion detection off.
    /// Covered by another app, the window made the page one nobody sees, and
    /// a call site's own camera loop stalled as it did with the page out of
    /// the window (see StageView.calls); Google Meet's mini window, drawn
    /// from that page, froze with it.
    func settleAwake() {
        let needed = inPictureInPicture || onCall
        NativePiP.keepAwake(for: self, active: needed)
        guard let web = built else { return }
        if needed {
            if !pausedOcclusion, NativePiP.occlusionDetectionEnabled(web) {
                NativePiP.setOcclusionDetection(web, enabled: false)
                pausedOcclusion = true
            }
        } else if pausedOcclusion {
            pausedOcclusion = false
            NativePiP.setOcclusionDetection(web, enabled: true)
        }
    }

    /// WebKit's report that this tab's page entered or left macOS's picture
    /// in picture. Keeps the page alive in its stage and out of App Nap while
    /// PiP is up, and releases both the moment PiP closes.
    func setPictureInPicture(_ on: Bool) {
        pictureInPictureGrace?.cancel()
        pictureInPictureGrace = nil
        if inPictureInPicture != on { inPictureInPicture = on }
        built?.inPictureInPicture = on
        settleAwake()
        if on {
            quiet?.invalidate()
            quiet = nil
            if suspended {
                stilled = false
                suspended = false
                built?.setAllMediaPlaybackSuspended(false) {}
            }
        } else {
            (built?.superview as? StageView)?.updateHeld()
            // Paused in picture in picture, its timer was dropped on the way
            // in: without another, the media keys stayed Search's for good.
            rearmQuiet()
        }
    }

    /// The countdown to `hush` again, for a page paused while its video was
    /// out, where `hush` would not act and nothing else restarts it.
    private func rearmQuiet() {
        guard !noisy, !floating, !inPictureInPicture, built != nil, quiet == nil else { return }
        quiet = Timer.scheduledTimer(withTimeInterval: MediaKeys.wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hush() }
        }
    }

    /// Hold this tab's view in its stage briefly after asking WebKit to enter
    /// macOS picture in picture, bridging the async gap until WebKit fires
    /// `_webView:hasVideoInPictureInPictureDidChange:`.
    func expectPictureInPicture() {
        guard !inPictureInPicture, let web = built else { return }
        web.inPictureInPicture = true
        pictureInPictureGrace?.cancel()
        let clear = DispatchWorkItem { [weak self, weak web] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pictureInPictureGrace = nil
                guard !self.inPictureInPicture else { return }
                web?.inPictureInPicture = false
                (web?.superview as? StageView)?.updateHeld()
            }
        }
        pictureInPictureGrace = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: clear)
    }

    /// Quiet long enough: the paused media muted, in the page and in each
    /// frame that played, so the Mac hands the media keys back. Never while
    /// the video is out in the floating window or macOS picture in picture.
    private func hush() {
        quiet = nil
        if !noisy { fullPace(false) }
        guard !noisy, !floating, !inPictureInPicture, built != nil else { return }
        // Paused last, with Search in front: it keeps the keys (idea 1350).
        guard services.web.mediaKeys().handsBack(self) else { return }
        handBack()
    }

    /// A page that plays sound keeps its timers at full pace while it is out
    /// of sight, as Chrome keeps an audible tab's, and for the ten seconds
    /// after its sound stops (hush), long enough for a player to move on to
    /// the next track. WebKit otherwise slows a hidden page's timers to one a
    /// second even while it plays, and a player that takes a few dozen timer
    /// hops between tracks — Spotify's, pinned behind another tab — sat
    /// silent between songs (idea 997). Nothing else changes: a hidden page
    /// still draws no frames.
    private func fullPace(_ on: Bool) {
        guard let built, pacing != on else { return }
        pacing = on
        let preferences = built.configuration.preferences
        let selector = NSSelectorFromString("_setHiddenPageDOMTimerThrottlingEnabled:")
        guard preferences.responds(to: selector),
              let method = class_getMethodImplementation(type(of: preferences), selector) else { return }
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method, to: Set.self)(preferences, selector, !on)
    }

    /// The media keys given back now: what played here, paused, is muted
    /// (MediaKeys.watch). Never while the video is out in the floating window
    /// or macOS picture in picture.
    func handBack() {
        guard !noisy, !floating, !inPictureInPicture, let built else { return }
        built.evaluateJavaScript(MediaKeys.hush, in: nil, in: Web.world) { _ in }
        for frame in media.frames {
            built.evaluateJavaScript(MediaKeys.hush, in: frame, in: Web.world) { _ in }
        }
    }

    /// The view and everything listening to it, gone — timers, video,
    /// sockets, and the document WebKit would otherwise keep in its
    /// back-forward cache. The tab keeps its address; `web` builds again the
    /// next time anyone asks for it.
    /// `closing`: the tab is closed or put down for good, nothing of its
    /// page wanted any more, and the page is closed at once (see the end).
    private func discard(closing: Bool = false) {
        passingVeils = []
        clearPullRequestStatus()
        pullRequestPreference = nil
        loadGeneration &+= 1
        typedAddress = nil
        seekingTwin = false
        sent = nil
        popupGesture.clear()
        if !blockedPopups.isEmpty { blockedPopups = [] }
        WebMIDI.reset(built)
        translationGone(sleeping: true)
        watch = []
        // The page still loading goes with its view, and what said so goes
        // first: its stopLoading below is heard by no one. Left set, a pin
        // put down mid-load spun on its row for good.
        if loading { loading = false }
        pacing = false
        ears.stop()
        noisy = false
        quiet?.invalidate()
        quiet = nil
        media.forget()
        // What the player paused went with the page: nothing to play again,
        // and the suspension with the view.
        stilled = false
        suspended = false
        pictureInPictureGrace?.cancel()
        pictureInPictureGrace = nil
        if inPictureInPicture { inPictureInPicture = false }
        callWatch?.stop()
        callWatch = nil
        if onCall { onCall = false }
        if capture.any { capture = Capture() }
        dropWaiting()
        cameraPaused = false
        microphonePaused = false
        NativePiP.keepAwake(for: self, active: false)
        guard let web = built else {
            pausedOcclusion = false
            return
        }
        services.turns.remove(web)
        InWindowFullScreen.ended(web)
        web.inPictureInPicture = false
        if pausedOcclusion {
            pausedOcclusion = false
            NativePiP.setOcclusionDetection(web, enabled: true)
        }
        DevToolsPackages.unload(web)
        (delegate as? Browser)?.cancelDisplay(for: web)
        built = nil
        // A process too busy to hear the view go would outlive it (#1264).
        Stuck.watch(web)
        // Back and Forward said what the view let go of could do. The next
        // view starts with nothing to go back to, and its observers only hear
        // a change: left as it was, a pin put down showed Back lit, and Back
        // did nothing. A tab that slept says it again as its history returns.
        steps()
        passkeyRelay.forget(web)
        let controller = web.configuration.userContentController
        Web.release(controller)
        controller.removeAllUserScripts()
        web.draftFrames.removeAll()
        // Other extension tabs still use this controller. Their existing
        // listeners need the relay, and their next documents need its script.
        if #available(macOS 15.4, *), Extensions.ownsPages(controller) {
            PopupGestureRelay.install(on: controller)
            controller.addUserScript(PopupGestureRelay.userScript)
            controller.add(services.web.drafts, contentWorld: Web.world, name: PageDrafts.name)
            controller.addUserScript(Armed.script(PageDrafts.script, .atDocumentStart, mainFrameOnly: false, in: Web.world))
        }
        web.onMenuClosed = nil
        web.onPull = nil
        web.leave = nil
        web.onTouch = nil
        web.onWheelZoom = nil
        web.onKeys = nil
        web.searchName = nil
        web.bookmarked = nil
        web.onBookmark = nil
        web.groundTitle = nil
        web.onGround = nil
        web.translating = nil
        web.onTranslate = nil
        web.onImage = nil
        web.pictureItems = nil
        web.onSearch = nil
        web.onGoTo = nil
        web.onOpenStep = nil
        web.stopLoading()
        // Every handler below is an empty closure rather than nil: some WebKit
        // builds (seen on macOS 14 and 15) call the handler without checking it,
        // so closing a tab crashed inside closeAllMediaPresentations (#1031).
        web.setAllMediaPlaybackSuspended(true) {}
        web.closeAllMediaPresentations {}
        // Detaching a view doesn't end capture or playback while something still holds it.
        web.setCameraCaptureState(.none) {}
        web.setMicrophoneCaptureState(.none) {}
        web.navigationDelegate = nil
        web.uiDelegate = nil
        SecureInput.resign(web)
        web.removeFromSuperview()
        SecureInput.scheduleRelease()
        // WebKit closes a page only when its view is freed, and a view let
        // go here can still be held a long while: by a call into the page
        // still waiting for its answer (going to sleep asks the page three
        // things, and each answer's closure holds the view), a picture being
        // taken, anything else that kept it. A page that doesn't answer — one
        // blocked or stuck — then never let go of its view, nor its view of
        // its process: closed and slept tabs left page processes of hundreds
        // of megabytes running for good (#1806). A view still there a moment
        // on has its page closed by hand: its process, with no page left,
        // ends (one too stuck to hear is ended by WebKit ten seconds later),
        // and whatever still waits on the page hears it is gone and lets the
        // view go. One freed by then went the usual way, untouched.
        //
        // A tab closed has nothing to wait for, and its page is closed now,
        // as Safari closes a tab's. Left to whatever let go of the view
        // last, that could be WebKit itself, in the middle of drawing: a
        // page still loading has asked to hear of its next frame (the first
        // frame's fade-in, a picture being taken), and WebKit holds the view
        // until that frame comes in. Freed there, the page went from under
        // the frame being drawn, and Search crashed in WebKit's display link
        // (#1863: ⌘W over tabs still loading). Closed here, the page stops
        // drawing first, and the view goes later with nothing left to draw.
        if closing { Web.close(web) } else { Web.close(web, ifHeldFor: Web.heldGrace) }
    }
}
