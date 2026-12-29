import SwiftUI
import WebKit

/// A web view that reads the two-finger swipe for itself.
final class PageView: WKWebView, NSTextContent {
    private var owner: PageServices?
    var pageServices: PageServices { owner ?? .live }

    func attach(to services: PageServices) {
        guard services !== owner else { return }
        owner?.turns.remove(self)
        owner?.views.remove(self)
        owner = services
        services.views.add(self)
    }

    // WKWebView is itself the AppKit text-input client while a DOM input is
    // focused. Annotate that responder; never move the caret to a second field.
    private var requestedContentType: NSTextContentType?
    private var currentCodeFocus: (() -> Bool)?
    private var codeTarget: MessageCodeTarget?
    private var codeFrame: WKFrameInfo?
    private var codeCheck: Task<Void, Never>?

    @objc dynamic var contentType: NSTextContentType? {
        get {
            guard requestedContentType == .oneTimeCode else { return requestedContentType }
            return hasCodeFocus ? .oneTimeCode : nil
        }
        set { requestedContentType = newValue }
    }

    private var hasCodeFocus: Bool {
        guard let window, window.isKeyWindow, window.firstResponder === self,
              window.attachedSheet == nil else { return false }
        return currentCodeFocus?() == true
    }

    func clearMessageCodeHint(untilRefocus: Bool = false) {
        guard let previous = codeTarget else { return }
        codeCheck?.cancel()
        codeCheck = nil
        contentType = nil
        currentCodeFocus = nil
        callAsyncJavaScript("window.__officeForms?.disarmCode(field);",
                            arguments: ["field": previous.field], in: codeFrame, in: Web.world) { _ in }
        // A scroll or mouse-up reports the same field again. After Escape it
        // stays dismissed; a fresh focus gets a new field token.
        if !untilRefocus {
            codeTarget = nil
            codeFrame = nil
        }
        inputContext?.invalidateCharacterCoordinates()
    }

    /// Give the original key to WebKit once, as in a normal text field.
    /// Calling inputContext.handleEvent directly consumes even an ordinary
    /// Escape with no menu, bypassing the site's keydown handler.
    func handleMessageCodeEscape(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 53,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              event.window === window, hasCodeFocus else { return false }
        let composing = inputContext?.client.hasMarkedText() == true
        keyDown(with: event)
        if !composing { clearMessageCodeHint(untilRefocus: true) }
        return true
    }

    func updateMessageCodeHint(_ target: MessageCodeTarget?, frame: WKFrameInfo,
                               checkTrust: @escaping (PageView, URL) async -> Bool = { web, page in
                                   guard let host = page.host(), let trust = web.serverTrust else { return false }
                                   return await MessageCodeTarget.trusts(trust, host: host)
                               }, current: @escaping () -> Bool) {
        guard target != codeTarget else { return }
        clearMessageCodeHint()
        guard let target else { return }
        codeTarget = target
        codeFrame = frame
        currentCodeFocus = current
        codeCheck = Task { [weak self] in
            guard let self else { return }
            let trusted = await checkTrust(self, target.page)
            guard !Task.isCancelled else { return }
            guard trusted, current() else { clearMessageCodeHint(); return }
            let armed = await withCheckedContinuation { continuation in
                self.callAsyncJavaScript("return !!window.__officeForms?.armCode(field);",
                                    arguments: ["field": target.field], in: frame, in: Web.world) { result in
                    continuation.resume(returning: (try? result.get()) as? Bool == true)
                }
            }
            guard !Task.isCancelled else { return }
            guard current(), armed else { clearMessageCodeHint(); return }
            contentType = .oneTimeCode
            inputContext?.invalidateCharacterCoordinates()
        }
    }

    /// Before WebKit can load anything into its store (Store.network).
    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        Store.network()
        super.init(frame: frame, configuration: configuration)
    }

    required init?(coder: NSCoder) { nil }

    var draftFrames: [WKFrameInfo] = []

    /// The page's document is in, WebKit's DOMContentLoaded: from here on
    /// the page is there to read, and what it still loads is its images,
    /// scripts and trackers. The loading line ends here, rather than waiting
    /// on them a third of the way along (LoadingLine). Set by the navigation
    /// delegate; watched, so `dynamic`.
    @objc dynamic var documentIn = false {
        didSet { if !documentIn { loadingSwipe = false } }
    }
    private var loadingSwipe = false

    func allowLoadingSwipe(_ allowed: Bool) { loadingSwipe = allowed }

    func reportScroll(free: Bool, mainFrame: Bool) {
        // A child can claim a scroll but cannot see the top-level
        // viewport's remaining pan distance.
        if free, !mainFrame, needsEdgeCheck { return }
        answer(free: free)
    }

    /// In the room off every screen (PageRoom), and seen there.
    private var inRoom = false

    /// True while a video in this view is out in macOS's picture in picture
    /// (or entering it), so StageView keeps the view in its window unseen.
    var inPictureInPicture = false

    var onMenuClosed: (() -> Void)?

    /// Two fingers spread on a peek open it as a tab, as zooming into it
    /// would make it bigger: the panel grows a little with the fingers, the
    /// trackpad taps once when letting go would open it, and lighter when
    /// the fingers come back under that. Only while the page isn't zoomed
    /// in: a page already zoomed takes its pinch as it always did.
    private var peekSpread: CGFloat = 0
    private var peekArmed = false
    static let peekOpens: CGFloat = 0.3

    override func magnify(with event: NSEvent) {
        stopSmartZoom()
        if !peekPinch(event.phase, by: event.magnification) { super.magnify(with: event) }
    }

    /// One step of a pinch on this page: false when it isn't a peek's to
    /// take, and the page zooms as usual. Also how a test pinches.
    @discardableResult
    func peekPinch(_ phase: NSEvent.Phase, by amount: CGFloat) -> Bool {
        guard let browser = navigationDelegate as? Browser, browser.peekTab?.built === self,
              magnification <= 1.001 || peekSpread != 0 else { return false }
        switch phase {
        case .began:
            peekSpread = 0
            peekArmed = false
        case .changed:
            peekSpread += amount
            let armed = peekSpread >= PageView.peekOpens
            if armed != peekArmed {
                NSHapticFeedbackManager.defaultPerformer.perform(armed ? .levelChange : .alignment, performanceTime: .now)
                peekArmed = armed
            }
            browser.peekPinch = max(0, min(1, peekSpread / PageView.peekOpens))
        case .ended, .cancelled:
            let open = peekArmed && phase == .ended
            peekSpread = 0
            peekArmed = false
            if open {
                browser.openPeekGrown()
            } else {
                withAnimation(Motion.quick) { browser.peekPinch = 0 }
            }
        default:
            break
        }
        return true
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        onMenuClosed?()
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        preparePageMenu(menu, with: event)
    }

    var menuState = PageMenuState()

    /// Whether the page is translated, and Translate Page / Show Original.
    var translating: (() -> Bool)?
    var onTranslate: (() -> Void)?
    var searchName: (() -> String?)?
    var onSearch: ((String) -> Void)?
    /// Go to a selected address: the selection the page told of as the
    /// right-click came (SelectionRelay), and when.
    var onGoTo: ((URL) -> Void)?
    /// Bookmark This Page, or Edit Bookmark… once it is kept: with
    /// Settings › Bookmarks from the right-click menu on.
    var bookmarked: (() -> Bool)?
    var onBookmark: (() -> Void)?
    /// Disable or Enable Picture in Picture on This Site (Browser.groundTitle).
    var groundTitle: (() -> String?)?
    var onGround: (() -> Void)?
    /// The link under this right-click only, told by PopupGestureRelay.
    var menuLink: (url: URL, at: Date)?

    /// The picture menu's items for a picture (Browser.pictureItems).
    var pictureItems: ((URL) -> [NSMenuItem])?
    /// Copy Image (true) or Download Image (false), this app's own.
    var onImage: ((URL, Bool) -> Void)?

    /// Told where a sideways swipe has got to, and nil when there is none.
    var onPull: ((Pull?) -> Void)?
    /// ⌘ held during a sideways swipe: opens the previous/next (or picked)
    /// history URL in a new tab instead of navigating this page (#1924).
    var onOpenStep: ((URL, Bool) -> Void)?
    /// What a swipe back means with nothing to go back to, where it means
    /// anything: a small window's first page was, a step back, no window at
    /// all (see Little.swift). Nil everywhere else, where back there does
    /// nothing. Only the swipe: it shows the disc and can be drawn back
    /// before letting go, and a mouse's back button can't, so a stray press
    /// would lose the page with no way to reopen it.
    var leave: (() -> Void)?
    /// Told the moment the page is reached for — a click, a scroll — so the
    /// picture of a tab waking up never stands between you and the page.
    var onTouch: (() -> Void)?
    /// Zooms its tab's page by a factor: ⌘ and a mouse wheel's notch, with
    /// Settings asking (WheelZoom).
    var onWheelZoom: ((CGFloat) -> Void)?
    /// Called after the stage has had a turn to size a newly attached view.
    var onAttached: (() -> Void)?
    /// The page's first frame is on screen (see showFirstFrame).
    var onFirstFrame: (() -> Void)?
    /// Told when the keys come to this page, however they got here — a
    /// click, or Tab walked past the other page's last field. With two
    /// pages up it makes this one the focused page (Browser.prepare), which
    /// is safe only because a page can't ask for the keys itself: Search
    /// doesn't implement WebKit's focus request, so element.focus() and
    /// window.focus() never make this view first responder. If that is ever
    /// added, it must not do so for the page that isn't focused.
    var onKeys: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        // WebKit asks for the keys itself as a page it loads arrives
        // (WebPageProxy::makeFirstResponder), and AppKit has already taken
        // them from whoever had them when it asks here. With the address
        // field up over the page, raised by ⌘T or ⌘L while the page was
        // still on its way, what was typed next went into the page's search
        // box instead (idea 495). The page says no and the field has them
        // back, where they were; a click on the page still takes them.
        if !Self.clicked, let browser, browser.fieldShowing, let window, AddressField.keepsKeys(for: browser, in: window) { return false }
        let took = super.becomeFirstResponder()
        if took { onKeys?() }
        return took
    }

    override func resignFirstResponder() -> Bool {
        // The page keeps its selection when the keys go elsewhere in the
        // window, as a page in a window that isn't in front keeps it in
        // Safari (idea 1176). WebKit's default clears it, and when the keys
        // come back it puts the caret at the very start of the box being
        // written in: a Google Doc beside another page jumped up, or to its
        // top, when clicked again after copying from the other one, and a
        // caret left for the address field came back at the start. WebKit
        // forgets the setting on a new page, so it is said each time.
        if let keep = Self.keepSelection, let page = Self.pageRef(of: self) { keep(page, true) }
        return super.resignFirstResponder()
    }

    private typealias PageRef = @convention(c) (AnyObject, Selector) -> UnsafeRawPointer?

    /// WKPageSetMaintainsInactiveSelection, WebKit's C call for it; nil if
    /// it's gone, and pages clear their selection as before.
    private static let keepSelection: (@convention(c) (UnsafeRawPointer, Bool) -> Void)? = {
        let webkit = dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW)
        return dlsym(webkit, "WKPageSetMaintainsInactiveSelection").map { unsafeBitCast($0, to: (@convention(c) (UnsafeRawPointer, Bool) -> Void).self) }
    }()

    static func pageRef(of web: WKWebView) -> UnsafeRawPointer? {
        let selector = NSSelectorFromString("_pageRefForTransitionToWKWebView")
        guard web.responds(to: selector), let method = class_getMethodImplementation(type(of: web), selector) else { return nil }
        return unsafeBitCast(method, to: PageRef.self)(web, selector)
    }

    var usesInWindowFullScreen = false
    var leavesInWindowFullScreenOnEntry = false

    /// The keys handed to a page as a click on it would leave them: the
    /// bench's `key`, in a probe that has no mouse.
    static var handedAsClick = false

    /// The event in hand is a press of the mouse: the keys go where it was.
    private static var clicked: Bool {
        if handedAsClick { return true }
        switch NSApp.currentEvent?.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: return true
        default: return false
        }
    }

    override func mouseDown(with event: NSEvent) {
        stopSmartZoom()
        // A press that reaches the page under a peek is a press beside the
        // panel, which puts the peek away (see Peek.swift); under the column
        // it is nobody's.
        if underCover(event, press: true) {
            if let browser, browser.peekInFront { browser.dismissPeek() }
            return
        }
        onTouch?()
        super.mouseDown(with: event)
    }

    // MARK: - a paused video filling the screen

    /// A video filling the screen and paused gets VisionKit's view laid over
    /// the whole page, a moment later: WebKit has looked into the frame on
    /// screen for text and a subject to lift (VKCImageAnalysisOverlayView).
    /// It has click recognizers of its own, and the one for a single click
    /// took every click, text under it or not: AppKit held the press back
    /// while it decided, the recognizer said yes, and the press never reached
    /// the page. The click that paused a YouTube video was the last the page
    /// heard: neither the video nor its play button played it again, only
    /// the space bar did. Hidden, it is out of the way of the clicks, and
    /// WebKit takes it away itself once the video plays. WebKit's switch
    /// for it (TextRecognitionInVideosEnabled) can't be turned off instead:
    /// the page's process asks all the same, and WebKit ends a process that
    /// asks for what is switched off, so the video's page crashed.
    private weak var hiddenAnalysis: NSView?

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        guard NSStringFromClass(type(of: subview)).hasPrefix("VKCImageAnalysisOverlayView") else { return }
        if fullscreenState != .notInFullscreen {
            subview.isHidden = true
            hiddenAnalysis = subview
        } else if subview === hiddenAnalysis {
            // The same view, back over a picture in the page: as WebKit has it.
            subview.isHidden = false
            hiddenAnalysis = nil
        }
    }

    // MARK: - under the column or a peek

    /// The pointer is over the page, but under something of the window's
    /// lying on it: the column out over the page while it is folded, or a
    /// peek and the dimming round it (Browser.covers). The window gives a
    /// click there to what is on top, but the page's own tracking area hears
    /// every move under it all the same — AppKit tracks by rectangle, not by
    /// what is in front — so WebKit went on lighting up links, opening menus
    /// that open on hover, showing their tooltips and turning the pointer
    /// into a hand or a caret over the column and the dimmed page (idea 418).
    /// Under cover the page is told once that the pointer has gone, and
    /// hears nothing more of it until it is back.
    private(set) var covered = false

    /// The browser of the window the page is in.
    var browser: Browser? {
        guard let window else { return nil }
        // A page may still be attached to the old window during a move.
        // Panels without a tab delegate use the window they are hosted in.
        guard let owner = navigationDelegate as? Browser else { return pageServices.windows?.browser(for: window) }
        if owner.window === window { return owner }
        return owner.windows.browser(for: window)
    }

    /// Whether the event is under cover, and if so, the page told so. A
    /// `press` is under cover only where something lies on the page: the
    /// column's edge while it is away, and the column sliding back in,
    /// hold back the pointer's moves alone (Browser.covers).
    private func underCover(_ event: NSEvent, press: Bool = false) -> Bool {
        guard let window, event.window == nil || event.window === window,
              let cover = browser?.cover(self, at: event.locationInWindow, press: press)
        else {
            covered = false
            return false
        }
        guard !covered else { return true }
        covered = true
        // Under the column the page keeps the pointer where it last heard
        // it, as Arc's does (Browser.Cover.column, idea 1703).
        guard PageView.toldGone(by: cover) else {
            NSCursor.arrow.set()
            return true
        }
        // WebKit reads a pointer leaving as one more move, where it left:
        // told it left from far outside the page, nothing in the page is
        // under it any more, and the pointer goes back to an arrow.
        if let gone = NSEvent.enterExitEvent(
            with: .mouseExited, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: [],
            timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil
        ) {
            super.mouseExited(with: gone)
        }
        NSCursor.arrow.set()
        return true
    }

    /// Whether the page is told the pointer has gone as `cover` comes over
    /// it: under a peek, a field or a panel, so nothing stays lit up; not
    /// under the column, so a hover menu the pointer was on as it went for
    /// the edge (Gmail's rail) opens under it, as in Arc (idea 1703).
    static func toldGone(by cover: Browser.Cover) -> Bool { cover == .over }

    /// Whether a move, an entry or a cursor update for the page is to go
    /// through: not under cover (see PointerGate).
    func hears(_ event: NSEvent) -> Bool { !underCover(event) }

    /// WebKit's tracking areas aren't the view's: their owner is an object of
    /// WebKit's own (WKMouseTrackingObserver) that hands each move straight
    /// to the page, past this view's mouseMoved. Each goes behind a gate of
    /// ours with the same rectangle and options, which asks the page first.
    private var gates: [PointerGate] = []

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        gateTrackingAreas()
    }

    /// `load` now, or in its turn while the page is out of sight (LoadTurns).
    func inTurn(_ load: @escaping LoadTurns.Load) { pageServices.turns.start(self, load) }

    /// WebKit draws the page in a view of its own, sized with this one, and
    /// AppKit rounds a view it sizes to the screen's pixels as it is seen at
    /// that moment. A peek is sized as it grows in, seen at 98%, so that view
    /// stayed a fraction of a pixel off once the peek was full size, and the
    /// page's text was soft until the window next changed size. Sized while
    /// seen scaled, a view meant to fill this one, off by no more than that
    /// rounding, is given this one's bounds, as at full size. Seen at its
    /// own size, AppKit's rounding is kept: it puts a side of a split half a
    /// point wide on whole pixels.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let window, window !== PageRoom.shared.window, !seenScaled,
           newSize.width >= 320, newSize.height >= 240 {
            PageView.lastSize = newSize
        }
        for view in subviews where view.autoresizingMask.contains([.width, .height]) && view.frame != bounds {
            let off = [view.frame.minX - bounds.minX, view.frame.minY - bounds.minY,
                       view.frame.maxX - bounds.maxX, view.frame.maxY - bounds.maxY]
            if off.allSatisfy({ abs($0) < 1.5 }), seenScaled { view.frame = bounds }
        }
    }

    /// The size the last page seen in a window was given, which a tab's new
    /// page starts at (Tab.build, #2488) until its stage sizes it.
    static var lastSize = NSSize(width: 1200, height: 800)

    /// Seen at another size than its own, as in a peek growing into place.
    private var seenScaled: Bool {
        let seen = convert(bounds, to: nil).size
        return abs(seen.width - bounds.width) > 0.01 || abs(seen.height - bounds.height) > 0.01
    }

    override func viewDidMoveToWindow() {
        stopSmartZoom()
        super.viewDidMoveToWindow()
        gateTrackingAreas()
        // In the room off every screen (PageRoom), an agent's or a script's
        // page counts as seen: WebKit took that window for covered, so the
        // page said `hidden`, stopped its animation frames and left a UI
        // that fades in invisible to read and outline (#1910). Out of it,
        // as any page again.
        let roomed = window != nil && window === PageRoom.shared.window
        if roomed != inRoom {
            inRoom = roomed
            PageRoom.seen(self, always: roomed)
        }
        // In sight now: a load waiting its turn starts (LoadTurns), and so
        // does a try at a site that couldn't be found (DNSRetry).
        if LoadTurns.inSight(self) {
            pageServices.turns.shown(self)
            DNSRetry.shown(self)
        }
        guard window != nil, onWindow != nil || onAttached != nil else { return }
        // Not in this very step: the stage puts the view in its window and
        // only then gives it its size, and a page asked to load before that
        // starts out laid out at no size.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            self.arrived()
            self.onAttached?()
        }
    }

    /// What is to be done once the view is in a window, and which wait that
    /// is: a timer left over from an earlier wait is no bound for this one.
    private var onWindow: (() -> Void)?
    private var waits: UInt64 = 0

    /// `then`, once this view is in a window, or after `limit` seconds with
    /// none — a view nobody is going to show still has to load.
    func whenInWindow(within limit: TimeInterval, _ then: @escaping () -> Void) {
        waits &+= 1
        let wait = waits
        onWindow = then
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { [weak self] in
            guard let self, self.waits == wait else { return }
            self.arrived()
        }
    }

    private func arrived() {
        guard let then = onWindow else { return }
        onWindow = nil
        then()
    }

    func gateTrackingAreas() {
        for area in trackingAreas {
            guard let owner = area.owner, owner !== self, !(owner is PointerGate) else { continue }
            let gate = PointerGate(page: self, target: owner as AnyObject)
            removeTrackingArea(area)
            // One WebKit has made again replaces our gate for the old one.
            for old in trackingAreas where old.options == area.options && (old.owner as? PointerGate)?.target === owner {
                removeTrackingArea(old)
            }
            addTrackingArea(NSTrackingArea(rect: area.rect, options: area.options, owner: gate, userInfo: area.userInfo))
            gates.append(gate)
        }
        // Gates whose area WebKit has since taken away go too.
        let live = Set(trackingAreas.compactMap { $0.owner as? PointerGate }.map(ObjectIdentifier.init))
        gates.removeAll { !live.contains(ObjectIdentifier($0)) }
    }

    override func mouseMoved(with event: NSEvent) {
        if underCover(event) { return }
        super.mouseMoved(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        if underCover(event) { return }
        super.mouseEntered(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if underCover(event, press: true) { return }
        super.rightMouseDown(with: event)
    }

    /// The side buttons a mouse has for back and forward — button 3 and 4.
    /// No standard hands out that numbering; it's the X11 button order
    /// (0 left, 1 right, 2 middle, 3 back, 4 forward) that most mouse
    /// drivers settled on regardless, so it's what a mouse's own firmware
    /// is tuned to send.
    override func otherMouseDown(with event: NSEvent) {
        if underCover(event, press: true) { return }
        switch event.buttonNumber {
        case 3 where canGoBack: goBack()
        case 4 where canGoForward: goForward()
        default: super.otherMouseDown(with: event)
        }
    }

    /// Logi Options+ sends its Back/Forward buttons as a swipe, not buttons
    /// 3 and 4 — deltaX 1 for back, -1 for forward, as Safari reads it.
    override func swipe(with event: NSEvent) {
        if event.deltaX > 0, canGoBack { goBack() }
        else if event.deltaX < 0, canGoForward { goForward() }
        else { super.swipe(with: event) }
    }

    // MARK: - keys the page didn't use

    /// nil after a navigation that could restore an older document with its own enabled keys.
    private var navigationMode: ModernKeys.Mode? = .off {
        didSet { navigationRevision &+= 1 }
    }
    private(set) var navigationRevision = 0

    func invalidateNavigationMode() {
        if navigationRevision != 0 { navigationMode = nil }
    }

    /// The keys lately handed to the page. WebKit sends a key the page didn't
    /// use back up the responder chain — the same event, a second time —
    /// where nothing takes it and macOS plays its "can't do that" sound.
    /// Editors that put the text in themselves (X's reply box, anything built
    /// on Draft.js) leave WebKit thinking their keys unused, and so does a
    /// game that moves on the arrows without saying so (#402). Safari keeps
    /// those quiet, and so does this view.
    ///
    /// Several, not the last one: WebKit answers a moment later, and keys
    /// pressed quickly — or held, repeating — arrive before the answer for
    /// the one before. Remembering only the last, every earlier key beeped.
    private var handed: [NSEvent] = []
    /// How many came back unused and were kept quiet, for the bench.
    static var quieted = 0

    override func keyDown(with event: NSEvent) {
        if let index = handed.firstIndex(where: { PageView.same($0, event) }) {
            handed.remove(at: index)
            PageView.quieted += 1
            return
        }
        handed.append(event)
        // A key the page did use never comes back: only the latest few are
        // kept, and none older than a couple of seconds.
        let now = event.timestamp
        handed.removeAll { now - $0.timestamp > 2 }
        if handed.count > 32 { handed.removeFirst(handed.count - 32) }
        let mode: ModernKeys.Mode = pageServices.prefs.singleKeyNavigation
            ? ModernKeys.browser(for: self).map(ModernKeys.Mode.init) ?? .off : .off
        if mode != navigationMode {
            navigationMode = mode
            callInSearch("globalThis.__searchModernKeys = {keys: new Set(keys), revision}",
                         arguments: ["keys": mode.keys, "revision": navigationRevision])
        }
        super.keyDown(with: event)
    }

    /// Escape went to the accounts under a box (ContentView.accountKeys):
    /// the page isn't told of its release either, which some dialogs close on.
    var escapeKept = false

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 53, escapeKept {
            escapeKept = false
            return
        }
        super.keyUp(with: event)
    }

    /// The same key press: the event WebKit sends back is the one it was
    /// given, and no two presses share a timestamp.
    static func same(_ one: NSEvent, _ other: NSEvent) -> Bool {
        one === other || (one.timestamp == other.timestamp && one.keyCode == other.keyCode && one.type == other.type)
    }

    // MARK: - the first frame

    /// A web view that has never drawn is opaque white. In a dark window that
    /// is a flash of it between a link that opens a tab and the page arriving,
    /// so a fresh view starts unseen, over the window's own ground, and comes
    /// in once WebKit says there is something on it worth seeing.
    var unpainted: Bool { firstFrame != .shown }

    private enum FirstFrame { case shown, held, looking, presenting }
    private var firstFrame = FirstFrame.shown

    /// WebKit says when the first frame is only through names outside the
    /// public framework, so it is asked whether it answers to them first. One
    /// that doesn't gets a view shown straight away, as before.
    func holdForFirstFrame() {
        let observe = NSSelectorFromString("_setObservedRenderingProgressEvents:")
        guard responds(to: observe) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(method(for: observe), to: Setter.self)(self, observe, PageView.firstFrame)
        firstFrame = .held
        alphaValue = 0
    }

    /// The first frame, shown once `look` has had it: dark pages (Dusk.swift)
    /// look at a page on a site not measured yet before it comes in, so a
    /// light one comes in already dark rather than white and then turned.
    /// Never more than a moment: a page isn't kept from you for a measure.
    /// A view not held still has `look` run, for what it does besides.
    func showFirstFrame(after look: (@escaping () -> Void) -> Void) {
        guard firstFrame == .held else { return look {} }
        firstFrame = .looking
        var done = false
        let show = { [weak self] in
            guard !done, let self, self.firstFrame == .looking else { return }
            done = true
            self.present()
        }
        look(show)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: show)
    }

    /// In, quickly: the page is there, and the fade only covers the frame
    /// between WebKit laying it out and putting it on screen.
    ///
    /// It waits until that frame has reached the window. WebKit reports it a
    /// few frames earlier, and fading in then showed the view's blank white.
    /// A view still being looked at (above) waits for that instead.
    func showFirstFrame() {
        guard firstFrame == .held else { return }
        present()
    }

    private func present() {
        firstFrame = .presenting
        afterNextPresentation { [weak self] in
            guard let self else { return }
            self.firstFrame = .shown
            self.onFirstFrame?()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.seconds(PageView.fadeIn)
                self.animator().alphaValue = 1
            }
        }
    }

    /// A web process that dies before it presents never answers, so the
    /// page comes in after a second regardless, rather than staying unseen.
    private func afterNextPresentation(_ then: @escaping () -> Void) {
        let presented = NSSelectorFromString("_doAfterNextPresentationUpdate:")
        guard responds(to: presented) else { return then() }
        var done = false
        let once = { if !done { done = true; then() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { once() }
        typealias After = @convention(c) (AnyObject, Selector, @escaping @convention(block) () -> Void) -> Void
        unsafeBitCast(method(for: presented), to: After.self)(self, presented) { DispatchQueue.main.async { once() } }
    }

    /// How long the page takes to fade in, and so how long a picture over it
    /// waits before it goes (see Tab.build).
    static let fadeIn: TimeInterval = 0.12

    /// _WKRenderingProgressEventFirstVisuallyNonEmptyLayout — the moment
    /// Safari takes down the picture it shows while a page comes back.
    static let firstFrame: UInt = 1 << 1

    // MARK: - two fingers sideways

    private enum Axis { case across, down }

    private var sideways: CGFloat = 0
    private var gatheredX: CGFloat = 0
    private var gatheredY: CGFloat = 0
    private var axis: Axis?
    /// Which way the gesture set off, decided once and kept. Turning round
    /// mid-swipe pulls the disc back; it never becomes the other disc.
    private var back = true
    /// The page's word on whether this swipe is its own. Nil until it says.
    private var free: Bool?
    /// Whether the page itself replied during this gesture, rather than free
    /// coming only from the 0.18 s fallback in tell().
    private var answered = false
    /// Pointer position of this gesture in CSS viewport points, for heard().
    private var swipePoint: CGPoint?
    private var asked: Date?
    /// Already went somewhere, or was refused: nothing more this gesture.
    private var spent = false
    /// The page said this gesture is its own, at any point — even after the
    /// fingers lifted, which is when a busy page's word can arrive.
    private var refused = false
    /// When the page last said a sideways scroll was its own. A gesture
    /// begun within a moment of that is the same scrolling going on (the
    /// page repeats itself at most ten times a second, see Swipe.watch).
    private var lastTaken: Date?
    /// When the page last scrolled up or down under the fingers or in the
    /// glide after them. A gesture begun within a moment of that is the same
    /// scrolling going on: a fast flick down that drifts sideways at its
    /// start went back a page (#1389). Safari reads it as scrolling too.
    private var scrolledDown: Date?
    /// This gesture began while the page was still scrolling (scrolledDown):
    /// only a plainly sideways one is a swipe, and never a mere flick.
    private var afterScroll = false
    /// The furthest the fingers have been this gesture. Letting go counts
    /// only near it: drawn back `giveBack` from there, the swipe is off, so
    /// taking it back is a shorter move than making it (#1389).
    private var peak: CGFloat = 0
    private var armedNow = false
    // Decide before handing the first horizontal event to WebKit. A page
    // that could scroll then cannot yield just by reaching its edge.
    private enum WheelRoute { case page, loadingWheel, loadingBack }
    private var wheelRoute: WheelRoute?
    private var showing = false
    private var going = false
    /// ⌘ held during an active two-finger swipe: releasing opens the destination
    /// page in a new tab instead of replacing this one (#1924).
    private var swipeNewTab = false
    /// This gesture went back or forward. The glide that follows the fingers
    /// lifting arrives after the page has gone, and WebKit hands it to the
    /// page coming back: it pulled that page sideways past its edge, where it
    /// stayed, and scrolled it away from where it was being put back (a
    /// GitHub list came back 181 points to the side and 961 short of where it
    /// was left). So the glide goes to no page at all.
    private var went = false
    // Until commit, WebKit's current item is still the page on screen.
    // goBack() would skip it, and on the first page there is no back item.
    var startsNewPage = false
    var pendingPage: WKNavigation?
    private var canStopForBack: Bool {
        pendingPage != nil && isLoading && backForwardList.currentItem != nil
    }
    private var canSwipeBack: Bool { canGoBack || leave != nil || canStopForBack }

    private var pulls = 0
    /// Armed and held there: in a moment the disc becomes the list of pages
    /// that way, and moving the fingers up or down picks one (as in Dia).
    private var holding: DispatchWorkItem?
    private var stops: [Stop]?
    private var items: [WKBackForwardListItem] = []
    private var picked = 0
    /// How far the fingers have gone up (or down, below nought) since the
    /// last step through the list.
    private var climbed: CGFloat = 0
    /// Settings › General › Hold a swipe to pick from history. Off unless
    /// asked for; off, a held swipe is a swipe like any other.
    static var holdsHistory = false
    /// Settings › Mouse and key habits › Trackpad taps on back and forward
    /// swipes. On unless turned off; off, a swipe arms, steps back and walks
    /// the list without a tap from the trackpad.
    static var swipeTaps = true
    /// How long armed before the list, and how far up or down a step is.
    private static let hold: TimeInterval = 0.45
    private static let step: CGFloat = 22

    /// How far the fingers travel before letting go means it. It was 110,
    /// and going back took a long reach across the trackpad — "too far",
    /// people said; Safari goes on less.
    private static let arm: CGFloat = 70
    /// A quick flick goes too, short of that, as it does in Safari: at least
    /// this far, within `flickTime` of setting off.
    private static let flick: CGFloat = 30
    private static let flickTime: TimeInterval = 0.25
    /// Drawn back this far from the furthest point, letting go goes nowhere.
    private static let giveBack: CGFloat = 20
    /// How long after the page last scrolled up or down a new gesture still
    /// counts as that scrolling, and how much more sideways than up or down
    /// it then has to set off to be a swipe.
    private static let scrollingOn: TimeInterval = 0.4
    private static let plainlySideways: CGFloat = 3
    /// Less than this and there is nothing to show yet — or nothing left to.
    private static let show: CGFloat = 6

    // MARK: - two fingers together

    // The pinch itself is WebKit's own: during the gesture it scales the
    // rendered layers on the GPU around the fingers and only lays the page
    // out again once they lift. Doing the same from here — a real change of
    // scale on every event — was measured at a few frames a second, and the
    // public `setMagnification(_:centeredAt:)` ignores its point and resets
    // the scroll besides, so the pinch stays with WebKit. What is handled
    // here is the one-shot gesture WebKit does not do well on its own.

    /// Two fingers, tapped twice: the block under them fills the width, the
    /// way Safari's smart zoom does; tapped again, the page is back at its
    /// own size with the same spot still under the fingers. The page picks
    /// the block — it is the only one that knows where a column ends.
    override func smartMagnify(with event: NSEvent) {
        guard allowsMagnification else {
            super.smartMagnify(with: event)
            return
        }
        smartZoom(at: convert(event.locationInWindow, from: nil))
    }

    var zoomState = PageZoomState()

    /// A mouse wheel's notches eased over a few frames (WheelGlide.swift).
    private(set) lazy var glider = WheelGlide(self) { [weak self] in self?.glide($0) }

    /// A step of a glided notch, straight to WebKit: it is no swipe.
    func glide(_ event: NSEvent) {
        super.scrollWheel(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        stopSmartZoom()
        onTouch?()
        if let zoom = onWheelZoom, let factor = WheelZoom.factor(event.wheel, on: pageServices.prefs.wheelZoom) {
            zoom(factor)
            return
        }
        if WheelGlide.on, stops == nil {
            if glider.take(event) { return }
            // Fingers on a trackpad take over from what is left of a notch.
            if event.hasPreciseScrollingDeltas { glider.stop() }
        }
        if event.phase == .mayBegin || event.phase == .began {
            went = false
            wheelRoute = nil
            Swipe.calm(self)
        }
        if went, event.momentumPhase != [] { return }
        // Up or down, by hand or in the glide after it (see scrolledDown).
        if event.phase == .changed || event.phase == .ended || event.momentumPhase != [] {
            if axis == .down || (event.momentumPhase != [] && abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)) {
                scrolledDown = Date()
            }
        }
        // Arm before handing the event to WebKit so the page's wheel listener
        // is queued ahead of the first sideways-leaning move, never behind it;
        // a gesture that starts up or down still never arms it (listenForSwipe).
        if event.momentumPhase == [], Swipe.followsTheMac,
           canSwipeBack || canGoForward,
           abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY),
           event.phase == .began || (event.phase == .changed && !spent && axis == nil && wheelRoute == nil) {
            // Even our own passive listener would make WebKit report a
            // wheel handler. A plain loading page needs no listener. Check
            // again at lift in case the page gained a scroller in between.
            wheelRoute = event.scrollingDeltaX > 0 ? loadingRoute : .page
            if wheelRoute != .loadingBack { listenForSwipe() }
        }
        // The page gets every event first and scrolls as it always did. The
        // swipe is only read, never taken — except while its list is open,
        // when up and down are picking a page, not scrolling this one. The
        // gesture's end still reaches the page, which saw it begin.
        if stops == nil || event.phase == .ended || event.phase == .cancelled {
            super.scrollWheel(with: event)
        }
        // Only a live trackpad gesture — not its glide afterwards, and not a
        // mouse wheel, which has no beginning or end to speak of.
        guard event.momentumPhase == [] else { return }
        // And only while the Mac says a swipe may go between pages.
        guard Swipe.followsTheMac else { return }

        switch event.phase {
        case .mayBegin, .began:
            sideways = 0
            gatheredX = 0
            gatheredY = 0
            axis = nil
            free = nil
            answered = false
            swipePoint = nil
            asked = nil
            spent = false
            refused = lastTaken.map { Date().timeIntervalSince($0) < 0.15 } ?? false
            afterScroll = scrolledDown.map { Date().timeIntervalSince($0) < PageView.scrollingOn } ?? false
            peak = 0
            armedNow = false
            showing = false
            swipeNewTab = event.modifierFlags.contains(.command)
            holding?.cancel()
            holding = nil
            stops = nil
            items = []
            // A disc still on its way out belongs to the last gesture. It is
            // already invisible; it is only taken off the stage so the next
            // one arrives fresh rather than fading back in.
            pulls += 1
            if going {
                going = false
                onPull?(nil)
            }
            if event.phase == .began, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
                track(event)
            }
        case .changed:
            track(event)
        case .ended:
            swipeNewTab = event.modifierFlags.contains(.command)
            release(modifiers: event.modifierFlags)
            wheelRoute = nil
        case .cancelled:
            wheelRoute = nil
            swipeNewTab = false
            spent = true
            settle(nil)
        default:
            break
        }
    }

    private var axisRatio: CGFloat { afterScroll ? PageView.plainlySideways : 1.3 }

    private func track(_ event: NSEvent) {
        guard !spent else { return }
        let local = convert(event.locationInWindow, from: nil)
        if bounds.contains(local) {
            let zoom = pageZoom > 0 ? pageZoom : 1
            let cssY = isFlipped ? local.y : bounds.height - local.y
            swipePoint = CGPoint(x: local.x / zoom, y: cssY / zoom)
        }
        if axis == nil {
            // The page listens from the first move that leans sideways,
            // before the gesture has said which way it means to go, so a
            // box or a grid that takes the start of a sideways gesture is
            // heard taking it (#1219); never for one that starts up or
            // down, the scrolling it would cost (listenForSwipe).
            if wheelRoute == nil, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY),
               canSwipeBack || canGoForward {
                listenForSwipe()
            }
            // A few points in, the gesture has shown which way it means
            // to go. Only a clearly sideways one is read further.
            gatheredX += abs(event.scrollingDeltaX)
            gatheredY += abs(event.scrollingDeltaY)
            sideways += event.scrollingDeltaX
            guard gatheredX + gatheredY > 6 else { return }
            axis = gatheredX > gatheredY * axisRatio ? .across : .down
            if axis == .down {
                scrolledDown = Date()
                spent = true
                return
            }
            back = sideways > 0
            // Nowhere to go that way, or the page was scrolling sideways
            // a moment ago: nothing to show, and nothing more to read
            // from this gesture.
            if refused || (back ? !canSwipeBack : !canGoForward) {
                spent = true
                return
            }
            asked = Date()
            if wheelRoute == nil { listenForSwipe() }
            if back, wheelRoute == .loadingBack, let point = swipePoint {
                // A nested panel can contain overscroll even without a
                // scrollbar. Hit-test while the fingers move, without
                // queuing the navigation behind a busy script at lift.
                let gesture = pulls
                let check = "return window.__officeSwipeCheck?.(x, y, -1)"
                callAsyncJavaScript(check, arguments: ["x": Double(point.x), "y": Double(point.y)],
                                    in: nil, in: Web.world) { [weak self] result in
                    guard let self, pulls == gesture, !spent, let taken = try? result.get() as? Bool else { return }
                    // Geometry can veto Back, never clear a wheel handler
                    // that appeared after the gesture began.
                    if taken { answer(free: false) }
                    else if free == nil { free = true; tell() }
                }
            }
            tell()
            return
        }
        sideways += event.scrollingDeltaX
        swipeNewTab = event.modifierFlags.contains(.command)
        if stops != nil {
            climb(event)
        } else {
            gatheredX += abs(event.scrollingDeltaX)
            gatheredY += abs(event.scrollingDeltaY)
            // A vertical scroll that wobbled sideways for its first few
            // points — common when scrolling a grid on a trackpad — turns
            // vertical right after. Let it go back to scrolling rather than
            // keeping the early sideways lock.
            if gatheredX <= gatheredY * axisRatio {
                axis = .down
                scrolledDown = Date()
                spent = true
                settle(nil)
                return
            }
        }
        tell()
    }

    /// The page has said whether the swipe would scroll something.
    func answer(free yes: Bool) {
        guard axis != .down else { return }
        if !yes {
            lastTaken = Date()
            refused = true
        }
        answered = true
        guard !spent else { return }
        guard yes else {
            free = false
            spent = true
            settle(nil)
            return
        }
        guard free == nil else { return }
        free = true
        tell()
    }

    /// Back from the first page, where that means leaving.
    private var leaves: Bool { back && !canGoBack && leave != nil && !canStopForBack }

    /// Not from inside the event: leaving closes the window this view is in,
    /// and the page with it.
    private func leaveSoon() {
        DispatchQueue.main.async { [weak self] in self?.leave?() }
    }

    /// Only the distance in the direction it set off in. Past the origin the
    /// other way is just nought.
    private var travel: CGFloat { max(0, back ? sideways : -sideways) }

    // While zoomed, silence from the page isn't evidence of an edge. The
    // visual viewport can pan even when the document hides horizontal overflow.
    private var needsEdgeCheck: Bool { magnification > 1 || pageZoom > 1 }

    private func tell() {
        let travel = travel
        peak = max(peak, travel)
        if free == nil, !needsEdgeCheck, let asked, Date().timeIntervalSince(asked) > 0.18 {
            // A page that never answers — a PDF, a page that failed to load —
            // still has to be leavable by hand.
            free = true
        }
        guard free == true else { return }

        // Drawn all the way back, the disc goes; drawn out again, it returns.
        // Nothing is decided until the fingers lift.
        guard travel >= PageView.show else {
            if showing { settle(nil) }
            return
        }

        // Armed only near the furthest the fingers went: drawn back a little
        // from there, it lets go of the page (the lighter tap says so).
        let armed = travel >= PageView.arm && travel > peak - PageView.giveBack
        if PageView.holdsHistory, stops == nil, armed != armedNow {
            holding?.cancel()
            holding = nil
            if armed {
                let hold = DispatchWorkItem { [weak self] in self?.openList() }
                holding = hold
                DispatchQueue.main.asyncAfter(deadline: .now() + PageView.hold, execute: hold)
            }
        }
        if armed != armedNow, stops == nil, PageView.swipeTaps {
            // Two different taps: one for reaching it, a lighter one for
            // stepping back from it, so you know without looking that
            // letting go now is safe.
            NSHapticFeedbackManager.defaultPerformer.perform(
                armed ? .levelChange : .alignment, performanceTime: .now
            )
        }
        armedNow = armed
        settle(Pull(back: back, travel: travel, armed: armed, going: false, stops: stops, picked: picked, leaves: leaves, newTab: swipeNewTab && !leaves))
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard showing, !going else { return }
        let held = event.modifierFlags.contains(.command)
        guard held != swipeNewTab else { return }
        swipeNewTab = held
        tell()
    }

    /// Held long enough: the pages that way, nearest to the fingers — at the
    /// bottom going back, at the top going forward — and that one picked.
    private func openList() {
        holding = nil
        guard !spent, armedNow, stops == nil else { return }
        let list = back ? Array(backForwardList.backList.suffix(8)) : Array(backForwardList.forwardList.prefix(8))
        guard list.count >= 2 else { return }
        items = list
        stops = list.map { Stop(title: $0.title ?? "", url: $0.url) }
        picked = back ? list.count - 1 : 0
        climbed = 0
        if PageView.swipeTaps { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        tell()
    }

    /// Through the list a step at a time, the list sliding with the fingers
    /// under a light that stays put, as in Dia: down brings the row above
    /// under it — further back, or nearer going forward — and up the row
    /// below. With natural scrolling the deltas run with the fingers,
    /// without it against them.
    private func climb(_ event: NSEvent) {
        guard let stops else { return }
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        climbed += -sign * event.scrollingDeltaY
        var moved = false
        while climbed >= PageView.step, picked < stops.count - 1 {
            picked += 1
            climbed -= PageView.step
            moved = true
        }
        while climbed <= -PageView.step, picked > 0 {
            picked -= 1
            climbed += PageView.step
            moved = true
        }
        // At either end, the fingers going on further count for nothing.
        climbed = max(-PageView.step, min(PageView.step, climbed))
        if moved, PageView.swipeTaps { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    }

    private var loadingRoute: WheelRoute {
        guard isLoading, documentIn, loadingSwipe, pendingPage == nil, canGoBack,
              !needsEdgeCheck, let skip = Swipe.canSkipWheelCheck(self) else { return .page }
        return skip ? .loadingBack : .loadingWheel
    }

    private func release(modifiers: NSEvent.ModifierFlags) {
        defer { spent = true }
        // Let go before the list came: it doesn't come now.
        holding?.cancel()
        holding = nil
        let reached = travel >= PageView.arm && travel > peak - PageView.giveBack
        let flicked = !afterScroll && travel >= PageView.flick && travel > peak - PageView.giveBack
            && (asked.map { Date().timeIntervalSince($0) <= PageView.flickTime } ?? false)
        // A quick flick can finish before the page's 50 ms wheel check replies
        // (free is still nil, not false). Wait for heard() to settle that word
        // rather than dropping the flick; if the page is busy and times out
        // while free is still nil, heard() refuses it.
        guard !spent, !refused, axis == .across, free != false, armedNow || reached || flicked || stops != nil else {
            settle(nil)
            return
        }
        // The glide is not the page's either way (see `went`).
        went = true
        // An unambiguous Back should not wait behind scripts in a loading
        // document. Keep pending links, zoom, history selection and Cmd on
        // their usual path. A page that can consume the wheel gets the last word.
        let plainBack = back && stops == nil && !modifiers.contains(.command)
        let route = plainBack && wheelRoute == .loadingBack ? loadingRoute : wheelRoute
        if plainBack, route == .loadingBack {
            go(modifiers: modifiers)
            return
        }
        // During a busy first paint there may be no wheel reply at all.
        // A hit test alone cannot clear a wheel handler.
        let needsWheelAnswer = plainBack && route == .loadingWheel
        let gesture = pulls
        let pending = pendingPage
        let current = backForwardList.currentItem
        // The page has the last word. WebKit scrolls a sideways box before
        // the page hears of the wheel event, and a page busy with each one —
        // a large Google Sheet — answers long after the fingers have lifted:
        // it was taken for a page with nothing to say, and the swipe went
        // back instead of scrolling the grid (#1219, #1184). Asked once
        // more, it answers after every wheel event it was sent, and says
        // which were its own.
        let zoom = pageZoom > 0 ? pageZoom : 1
        let fallback = CGPoint(x: bounds.midX / zoom, y: bounds.midY / zoom)
        let checkPoint = answered && !needsEdgeCheck ? nil : (swipePoint ?? fallback)
        heard(check: checkPoint, deltaX: back ? -1 : 1, refuseOnTimeout: free == nil) { [weak self] taken in
            guard let self, pulls == gesture else { return }
            // The load can finish while the page answers. Once committed,
            // use ordinary Back. Never stop a replacement or step past a
            // page whose pending load was cancelled elsewhere.
            let committed = pending != nil && pendingPage == nil && backForwardList.currentItem !== current
            let samePage = pendingPage === pending && backForwardList.currentItem === current
            guard !refused, !taken, !needsWheelAnswer || answered, samePage || committed else {
                // Its own after all: the rest of the glide is the page's.
                went = false
                settle(nil)
                return
            }
            go(modifiers: modifiers)
        }
    }

    /// Resolves the URL the current swipe gesture would open, if any.
    func swipeTargetURL(back overrideBack: Bool? = nil) -> URL? {
        if stops != nil, items.indices.contains(picked) { return items[picked].url }
        let goingBack = overrideBack ?? back
        return goingBack ? backForwardList.backItem?.url : backForwardList.forwardItem?.url
    }

    /// Commits a swipe step in the given direction with `modifiers`: ⌘ opens
    /// the destination page in a new tab (in front with ⇧⌘), leaving this tab
    /// untouched (#1924). Returns true when handled as a new-tab open.
    @discardableResult
    func commitSwipeInNewTab(back overrideBack: Bool? = nil, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.contains(.command), let url = swipeTargetURL(back: overrideBack) else { return false }
        onOpenStep?(url, modifiers.contains(.shift))
        return true
    }

    private func go(modifiers: NSEvent.ModifierFlags) {
        let inNewTab = modifiers.contains(.command)
        going = true
        settle(Pull(back: back, travel: travel, armed: true, going: true, stops: stops, picked: picked, leaves: leaves, newTab: inNewTab && !leaves))
        if commitSwipeInNewTab(modifiers: modifiers) {
            // Opened in a new tab; keep this tab where it is.
        } else if stops != nil, items.indices.contains(picked) {
            let item = items[picked]
            afterTheBounce { [weak self] in self?.go(to: item) }
        } else if back && canStopForBack {
            if !inNewTab { stopLoading() }
        } else if leaves {
            if !inNewTab { leaveSoon() }
        } else if back {
            afterTheBounce { [weak self] in self?.goBack() }
        } else {
            afterTheBounce { [weak self] in self?.goForward() }
        }
        pulls += 1
        let mine = pulls
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            guard let self, pulls == mine else { return }
            going = false
            swipeNewTab = false
            settle(nil)
        }
    }

    /// Tell every frame to listen to the wheel for two seconds
    /// (Swipe.watch): only a gesture that may be a
    /// swipe needs the page's word, and a page listening to the wheel all
    /// the time costs every scroll.
    private func listenForSwipe() {
        if wheelRoute == nil { wheelRoute = .page }
        let arm = "window.__officeSwipeArm && window.__officeSwipeArm(2000); true"
        // The main frame at once; the others once WebKit has said which
        // they are.
        evaluateJavaScript(arm, in: nil, in: Web.world) { _ in }
        let pick = NSSelectorFromString("_frames:")
        guard responds(to: pick) else { return }
        typealias Frames = @convention(c) (AnyObject, Selector, @escaping @convention(block) (AnyObject?) -> Void) -> Void
        let frames = unsafeBitCast(method(for: pick), to: Frames.self)
        frames(self, pick) { [weak self] root in
            MainActor.assumeIsolated {
                guard let self else { return }
                var nodes: [AnyObject] = root.map { [$0] } ?? []
                var seen = 0
                while let node = nodes.popLast(), seen < 200 {
                    seen += 1
                    if let info = node.value(forKey: "info") as? WKFrameInfo, !info.isMainFrame {
                        self.evaluateJavaScript(arm, in: info, in: Web.world) { _ in }
                    }
                    nodes += (node.value(forKey: "childFrames") as? [AnyObject]) ?? []
                }
            }
        }
    }

    /// Once the page has said all it has to about the wheel events it was
    /// sent: its answers come back in order, ahead of this one. A page that
    /// can't answer — a PDF, a page that failed — or that is stuck for a
    /// second is not waited on longer.
    private func heard(check point: CGPoint?, deltaX: Double, refuseOnTimeout: Bool, _ then: @escaping (Bool) -> Void) {
        final class Once { var done = false }
        let once = Once()
        let finish = { (taken: Bool) in
            guard !once.done else { return }
            once.done = true
            then(taken)
        }
        // A commit destroys the outgoing document's timers. While a new
        // page is pending, ask the visible page now and give its wheel
        // replies the same 80 ms here, where the wait survives the commit.
        let waitInApp = pendingPage != nil
        let args: [String: Any] = [
            "waitInApp": waitInApp,
            "check": point != nil,
            "x": Double(point?.x ?? 0),
            "y": Double(point?.y ?? 0),
            "dx": deltaX,
        ]
        callAsyncJavaScript(Swipe.heard, arguments: args, in: nil, in: Web.world) { result in
            let taken = (try? result.get()) as? Bool ?? false
            MainActor.assumeIsolated {
                if waitInApp {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { finish(taken) }
                } else {
                    finish(taken)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { finish(refuseOnTimeout) }
    }

    /// Pinched in, the sides still bounce (Swipe.calm), and a swipe back
    /// from the left edge is a pull past it. A step within the same page —
    /// a #footnote, a #section, an address the page changed — taken while
    /// that stretch is still out, or on its way back, has WebKit drop the
    /// scroll position it would restore and leave the stretch where it was:
    /// the page sat 50 to 60 points past its edge, with a blank strip down
    /// that side, and at the footnote rather than where you were (#842). So
    /// the step waits until the page is back inside its edges, which a
    /// stretch let go of takes about a quarter of a second, and a beat
    /// more; never longer than a second. At its own size nothing bounces,
    /// and it goes at once.
    private func afterTheBounce(_ step: @escaping () -> Void, waited: Int = 0, inside: Bool = false) {
        guard magnification > 1, waited < 20 else { step(); return }
        evaluateJavaScript(PageView.inside, in: nil, in: .defaultClient) { [weak self] result in
            guard let self else { return }
            // A page that can't answer is not held up.
            let now = (try? result.get()) as? Bool ?? true
            if now, inside { step(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.afterTheBounce(step, waited: waited + 1, inside: now)
            }
        }
    }

    /// Whether what is on screen is inside the page's edges, sideways.
    private static let inside = """
    (function () {
      var v = window.visualViewport, d = document.documentElement;
      if (!v || !d) return true;
      var wide = Math.max(d.scrollWidth, d.clientWidth);
      return v.pageLeft > -0.5 && v.pageLeft + v.width < wide + 0.5;
    })()
    """

    private func settle(_ pull: Pull?) {
        if pull == nil {
            holding?.cancel()
            holding = nil
            stops = nil
            items = []
        }
        showing = pull != nil
        onPull?(pull)
    }

}

/// The owner of one of a page's tracking areas in place of WebKit's own:
/// it hands WebKit's object each move, entry and cursor update the page
/// hears, and keeps back those under a peek or the column (idea 418).
/// Leaving always goes through, so nothing stays lit up.
final class PointerGate: NSResponder {
    private weak var page: PageView?
    private(set) weak var target: AnyObject?

    init(page: PageView, target: AnyObject) {
        self.page = page
        self.target = target
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    private func pass(_ selector: Selector, _ event: NSEvent, always: Bool = false) {
        guard let target, target.responds(to: selector) else { return }
        if !always, let page, !page.hears(event) { return }
        _ = target.perform(selector, with: event)
    }

    /// The page in the window's title bar keeps the window still while the
    /// pointer is over it there (DragStrip.Strip.holdForPage, idea 935).
    private func aim(_ event: NSEvent) {
        guard let page, event.window == nil || event.window === page.window else { return }
        DragStrip.Strip.holdForPage(page, at: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) { aim(event); pass(#selector(NSResponder.mouseMoved(with:)), event) }
    override func mouseEntered(with event: NSEvent) { aim(event); pass(#selector(NSResponder.mouseEntered(with:)), event) }
    override func cursorUpdate(with event: NSEvent) { pass(#selector(NSResponder.cursorUpdate(with:)), event) }
    override func mouseExited(with event: NSEvent) {
        DragStrip.Strip.releaseForPage(page?.window)
        pass(#selector(NSResponder.mouseExited(with:)), event, always: true)
    }
}
