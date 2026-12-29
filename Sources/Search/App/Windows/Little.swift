import Combine
import SwiftUI

// A small window for a link from another app, and for a tab you already
// have (Open in Small Window): the page, and a thin line over it with the
// site, Open in Search and nothing else — to read and close, or to keep.
// Arc calls it Little Arc; the idea came to Search as #227.
//
// On for a new install, in Settings › General; an install from before it
// was the default keeps it off, and a link from Mail opens in the browser's
// window, as it always did, until it is turned on (see
// Preferences.settleLittleLinks).
//
// The page is a tab of its own, as a peek is (see Peek.swift), only in a
// window of its own: Open in Search moves it into the browser's row, where
// the space on screen is, loaded as it is and nothing loaded twice.
//
// It comes alone. The browser's window stays where it was — closed, in the
// Dock, behind another app — until Open in Search asks for it (see
// Links.little).

/// All the small windows for one Search application. No monitor is
/// installed until the first appears, and closing the last removes it.
@MainActor
final class LittleWindows {
    private let input: WindowInput?
    private var watching = Set<AnyCancellable>()
    private var open: [LittleWindow] = []

    init(input: WindowInput?) { self.input = input }

    /// A link from another app, in a small window in front of it.
    /// `front: false` makes it without showing it — for the bench, which
    /// must never put a window on screen.
    func show(_ url: URL, for browser: Browser, front: Bool = true, space: UUID? = nil) {
        guard browser.windows.littleWindows === self else { return }
        let tab = Tab(services: browser.pageServices, configuration: browser.pageServices.configuration(space: space ?? browser.spaceID))
        browser.prepare(tab)
        tab.go(to: url)
        show(tab, for: browser, front: front, space: space)
    }

    /// A page already made for it: a new window a small window's page asked
    /// for (see Browser's createWebViewWith), which WebKit loads itself, or
    /// a tab lifted out of the row (`lifted`).
    func show(_ tab: Tab, for browser: Browser, front: Bool = true, lifted: Bool = false, space: UUID? = nil) {
        // Not in the row until kept: extensions are told of it here, as of a
        // peek (see Extensions.openedAside). A tab lifted from the row is
        // told once the row has let it go (Extensions.follow), not twice.
        guard browser.windows.littleWindows === self, tab.services === browser.pageServices else { return }
        if #available(macOS 15.4, *), !lifted { browser.extensionOwner.openedAside(tab) }
        // A page a small window's page opened has its opener's sign-ins
        // (WebKit hands it the opener's configuration), whatever space the
        // browser's window shows by now; a lifted tab has its row's.
        let opener = lifted ? nil : tab.opener.flatMap(holding)
        let over = front && !Store.testing && !lifted && browser.windows.stayBehind.overFullScreenApp()
        let little = LittleWindow(tab: tab, browser: browser, group: self, space: space,
                                  loaded: space ?? opener?.loadedSpace ?? browser.spaceID, overFullScreen: over)
        little.lifted = lifted
        little.liftedSpace = lifted ? browser.spaceID : nil
        // A tab from the row has its own history: back from its first page
        // goes nowhere, as in the row, rather than closing the window.
        if lifted { tab.leave = nil }
        // A step down and in from the newest one on screen, so that five
        // links from Mail are five windows you can see are there, not one
        // on top of four.
        if let last = open.last(where: { $0.window.isVisible }) {
            little.window.cascadeTopLeft(from: last.window.cascadeTopLeft(from: .zero))
            little.cascaded = true
        }
        open.append(little)
        watch()
        // Never a test run's in front: a probe started hidden stays off every screen.
        guard front, !Store.testing else { return }
        // On the desktop you are on, another app's full screen too (see
        // `behavior`), never a switch to the desktop Search last had.
        OneWindow.onActiveSpace(little.window, after: nil) { little.window.makeKeyAndOrderFront(nil) }
        little.came(over: browser.windows.stayBehind.takeCameOver())
        // It has the keys already, with the app in full screen still the app
        // in front: making Search that is what switches desktops.
        if over { return }
        // Asked again if the app in front didn't hand the front over: the
        // address field from any app is a panel that never made Search the
        // app in front, so a plain activate() left the window behind (#1494).
        // This window alone: the browser's stay behind the app it came
        // from (idea 1675).
        Links.comeForward(alone: true)
    }

    /// The small windows open now, newest last — for the bench.
    var all: [LittleWindow] { open }

    /// The small window a key was pressed in, if it was one.
    func owning(_ window: NSWindow?) -> LittleWindow? {
        guard let little = LittleWindow.owning(window), little.group === self else { return nil }
        return little
    }

    /// The small window a tab is the page of, if it is one's.
    func holding(_ id: Tab.ID) -> LittleWindow? {
        open.first { $0.tab.id == id }
    }

    /// Tabs lifted out of this window's row. A quit writes them back into
    /// it (see Browser.writeSession); a link from another app is not one
    /// of them, and goes when its window does.
    func parked(beside browser: Browser, space: UUID) -> [Tab] {
        open.filter { $0.browser === browser && $0.space(in: browser) == space }.map(\.tab)
    }

    /// The browser window a tab was lifted from is closing, with another of
    /// its profile still open: that one keeps the tab now, so a quit still
    /// writes it down, and ⇧⌘T after closing it still finds a row.
    func rehome(from leaving: Browser, to heir: Browser) {
        guard heir.windows.littleWindows === self else { return }
        for little in open where little.browser === leaving {
            little.browser = heir
            // Its page's delegate too, or a crash there reached the
            // closed window, or nobody, and the page stayed white.
            // Keep the detached window's swipe and zoom subscriptions.
            little.tab.delegate = heir
            little.tab.events = heir.tabEvents
            if let space = little.liftedSpace, !heir.spaces.contains(where: { $0.id == space }) {
                little.liftedSpace = heir.spaceID
            }
        }
    }

    /// A space's sign-ins changed: a small window whose page loaded in it
    /// opens again with the space's other store, as its tabs in the windows
    /// do (see Browser.setSpaceSignIns).
    func rehome(in space: UUID) {
        for little in open where little.loadedSpace == space {
            // An extension's page has its own configuration, as Move to
            // Space leaves it: not a site whose sign-ins the space holds.
            guard little.tab.address.flatMap({ Browser.extensionHost(of: $0) }) == nil else { continue }
            little.tab.rehome(in: space, includingBench: true)
            // Its page is drawn here, not by the row: build the new view
            // now, rather than leave the window blank until something asks.
            _ = little.tab.wake()
        }
    }

    /// The small windows' tabs as the Mac stacks their windows, the one in
    /// front first; any never shown after them, newest first. The browser's
    /// switcher shows them in this order, beside its tabs.
    var stacked: [Tab.ID] {
        // The Mac lists windows it has never shown too, oldest first: only
        // the ones on screen have a place in the stack.
        let stack = NSApp.orderedWindows.filter(\.isVisible)
        let depth = { (little: LittleWindow) in stack.firstIndex { $0 === little.window } ?? stack.count }
        return open.reversed().enumerated()
            .sorted { (depth($0.element), $0.offset) < (depth($1.element), $1.offset) }
            .map(\.element.tab.id)
    }

    /// ⌃Tab in a small window: the browser's switcher as it looks from
    /// here, the tabs as the planet and the small windows as its moons,
    /// walked from this moon. One for all of them, so the moons' order is
    /// the same whichever one it starts in; it shows over the one it started
    /// in, its home.
    let switcher = TabSwitcher()

    /// The browser whose tabs are the planet for this gesture: the window
    /// in front, as Open in Search takes.
    fileprivate(set) weak var planet: Browser?

    /// The last one brought forward on a test run, which never puts one
    /// on a screen — for the bench.
    fileprivate(set) var fronted: Tab.ID?

    /// The last one ⌘P printed on a test run, which shows no print sheet.
    fileprivate(set) var printed: Tab.ID?

    /// A browser window made key: the person went to the browser, so a
    /// small window closed after that leaves Search in front. Not in the
    /// moment the small window comes in, when macOS may make the browser's
    /// window key on its way (see StayBehind).
    func browserWindowBecameKey(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        for little in open where little.cameOver != nil && now - little.cameOverAt >= StayBehind.window {
            little.cameOver = nil
        }
    }

    /// The app handed the front on a test run, which activates nothing —
    /// for the bench.
    fileprivate(set) var handedBack: pid_t?

    /// The card the switcher is on, or the one clicked: a small window
    /// forward, or a tab in its browser window.
    func commit(picking id: Tab.ID? = nil) {
        guard let target = switcher.finish(picking: id) else { return }
        if let little = holding(target) { little.front() } else { planet?.bringForward(target) }
    }

    /// Its own key monitor, the only one that handles a small window's keys.
    /// A browser window's (ContentView.watchKeys) leaves them alone: a link
    /// that launched the app has no browser window at all, and a key the
    /// page should have first was gone before it got there.
    /// Letting go of ⌃, and a click while the switcher is up, in whichever
    /// small window it is up in. The browser windows' own monitors hear
    /// these too, and leave them: a small window isn't theirs.
    private func watch() {
        guard watching.isEmpty, let input else { return }
        input.publisher(matching: [.keyDown, .flagsChanged, .leftMouseDown])
            .sink { [weak self] input in
                guard let self, !input.consumed else { return }
                if self.take(input.value) { input.consume() }
            }.store(in: &watching)
        input.deactivations.sink { [weak self] in self?.switcher.cancel() }.store(in: &watching)
        if case .application = input {
            NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
                .compactMap { $0.object as? NSWindow }
                .sink { [weak self] window in
                    guard let self, let registry = self.open.first?.tab.services.windows,
                          registry.isBrowserWindow(window) else { return }
                    self.browserWindowBecameKey()
                }.store(in: &watching)
        }
    }

    fileprivate func remove(_ little: LittleWindow) {
        open.removeAll { $0 === little }
        guard open.isEmpty else { return }
        watching.removeAll()
        switcher.cancel()
        planet = nil
    }

    private func take(_ event: NSEvent) -> Bool {
        if event.type == .keyDown { return handle(event) == nil }
        guard switcher.active, let little = owning(event.window), switcher.home == little.tab.id else { return false }
        if event.type == .flagsChanged {
            if !little.spaces.shortcuts.recentHeld(event.modifierFlags) { commit() }
            return false
        }
        guard let height = little.window.contentView?.bounds.height else { return false }
        let at = event.locationInWindow
        return switcher.click(at: CGPoint(x: at.x, y: height - at.y), pick: { commit(picking: $0) }, close: { id in
            if let card = self.holding(id) { card.act(.close, in: self.switcher) }
            else { self.planet?.act(.close, onCard: id, in: self.switcher) }
        })
    }

    /// A key press on the app, before its window has it: nil when a small
    /// window took it.
    func handle(_ event: NSEvent) -> NSEvent? {
        guard let little = owning(event.window) else { return event }
        if little.pageFirst(event) { return event }
        if little.take(event) { return nil }
        if little.leaveCaretKey(event) { return nil }
        return event
    }
}

@MainActor
final class LittleWindow: NSObject, NSWindowDelegate {
    fileprivate weak var group: LittleWindows?
    private let switcher: TabSwitcher

    let tab: Tab
    /// Taken out of the row, rather than opened for a link. A quit puts it back.
    fileprivate(set) var lifted = false
    /// The space it was lifted from: a quit writes it back there, not into
    /// whatever space is on screen then.
    fileprivate(set) var liftedSpace: UUID?
    /// The browser it was opened for: the planet for ⌃Tab when no window is in front.
    fileprivate weak var browser: Browser?
    /// The space chosen for its page (see Links.open), whose sign-ins it
    /// loaded with; nil for the space of the window it was opened for.
    let chosenSpace: UUID?
    /// The space whose sign-ins its page loaded with, fixed when it opens:
    /// a later switch in the window it was opened for, or a rehome, leaves
    /// the page's sign-ins as they were. A script reads it as the window's
    /// `space` (Scripting.swift).
    let loadedSpace: UUID
    fileprivate let window: NSWindow
    private var kept = false
    /// Placed a step down from another one, not where anybody put it: the
    /// place is not worth keeping until it is moved or resized. Closed in
    /// any order, a stack of them walked the kept place across the screen.
    fileprivate var cascaded = false
    /// What it says for a moment at its foot: "Address copied".
    private let note = LittleNote()
    private let feedback = PassthroughSubject<TabNotice, Never>()
    private var readout: AnyCancellable?
    private var opening: AnyCancellable?
    private var keeping: AnyCancellable?
    /// The list of other spaces under Open in's chevron.
    let spaces: LittleSpaces
    /// No smaller than this, by hand or from a kept place.
    private static let smallest = NSSize(width: 420, height: 320)

    /// Closed as its button closes it — for the bench.
    func close() { window.performClose(nil) }

    /// What it draws, for the bench's picture of it.
    var contentView: NSView? { window.contentView }

    /// Its window, for the bench to press keys on, and what its foot says.
    var windowNumber: Int { window.windowNumber }
    var said: String? { note.text }

    /// AppKit and AppleScript start with an actual window. Its delegate
    /// identifies the owning small window without an application lookup.
    static func owning(_ window: NSWindow?) -> LittleWindow? {
        guard let little = window?.delegate as? LittleWindow,
              little.group?.holding(little.tab.id) === little else { return nil }
        return little
    }

    /// The space a lifted tab is written into: the one it came from, or the
    /// one on screen once that space has been deleted.
    fileprivate func space(in browser: Browser) -> UUID? {
        guard lifted, let liftedSpace else { return nil }
        return browser.spaces.contains { $0.id == liftedSpace } ? liftedSpace : browser.spaceID
    }

    /// In front, with the keys, as a click on it would leave it.
    func front() {
        guard !Store.testing else { group?.fronted = tab.id; return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        OneWindow.onActiveSpace(window, after: nil) { window.makeKeyAndOrderFront(nil) }
        if let app = tab.services.windows?.stayBehind.takeCameOver() { came(over: app) }
        Links.comeForward(alone: true)
    }

    /// The app it was opened over for a link, to hand the front back to
    /// when it closes (reported by email): closed, the Mac made the
    /// browser's window key and brought it over the app you were in. Nil
    /// once a browser window has been used meanwhile, and for one opened
    /// from inside Search: closing it then leaves Search as it is.
    fileprivate(set) var cameOver: pid_t?
    fileprivate var cameOverAt: TimeInterval = 0

    /// Opened over `app`, now or at `at` (the bench's clock).
    func came(over app: pid_t?, at: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        cameOver = app
        cameOverAt = at
    }

    /// Whom closing a small window hands the front back to: the app it came
    /// over, when it is the window in use (in front, with the keys), no
    /// other small window is on screen to take the keys, and the browser
    /// wasn't used meanwhile (`cameOver` is nil then). Nil leaves the
    /// front to the Mac, which gives it to Search's next window.
    nonisolated static func handBack(cameOver: pid_t?, own: pid_t, inUse: Bool, othersShown: Bool) -> pid_t? {
        guard let cameOver, cameOver != own, inUse, !othersShown else { return nil }
        return cameOver
    }

    /// Closed by its button, ⌘W, Escape or a swipe back (not Open in
    /// Search): the app it came over goes back in front, before the Mac
    /// can bring the browser's window over it.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let others = group?.all.contains { $0 !== self && $0.window.isVisible && !$0.window.isMiniaturized } ?? false
        let inUse = Store.testing || (NSApp.isActive && window.isKeyWindow)
        guard let pid = LittleWindow.handBack(cameOver: cameOver, own: ProcessInfo.processInfo.processIdentifier,
                                              inUse: inUse, othersShown: others)
        else { return true }
        cameOver = nil
        guard !Store.testing else {
            group?.handedBack = pid
            return true
        }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return true }
        // Its own front window only, as it was: never all of its windows.
        if #available(macOS 14, *) { NSApp.yieldActivation(to: app) }
        app.activate(options: [])
        return true
    }

    /// How it sits among the Mac's desktops (idea 1557): over whatever is
    /// on screen, another app in full screen included, as the floating
    /// video and the address field from any app do. A plain window could
    /// only open on a desktop of its own: over an app in full screen, macOS
    /// slid away to the desktop, and closed there, the app you were in
    /// seemed gone until the Dock brought it back. Such a window can't go
    /// full screen or into Split View itself, where it stopped answering;
    /// the green button zooms it, and Open in Search (⌘O) is the way to a
    /// whole window.
    ///
    /// It moves to the desktop you are on whenever it is made active, not
    /// only for the moment it is ordered in (reported by email): Search is
    /// made the app in front a moment after the window is ordered in, and
    /// by then OneWindow.onActiveSpace had already taken the move back, so
    /// over an app in full screen that activation slid you to another
    /// desktop to show it. With the move kept, being made active never
    /// switches desktops: the window comes to the one on screen.
    nonisolated static let behavior: NSWindow.CollectionBehavior = [.fullScreenAuxiliary, .fullScreenDisallowsTiling, .moveToActiveSpace]

    /// Over another app in full screen, a panel that doesn't activate
    /// Search, as the address field from any app and the floating video
    /// are: macOS lets only such a panel of an app with a Dock icon onto
    /// another app's full-screen desktop. A plain window, whatever its
    /// collection behavior, opened on another desktop and took you there
    /// (reported by email, twice). Anywhere else, a plain window as before.
    static func make(overFullScreen: Bool) -> NSWindow {
        let frame = NSRect(x: 0, y: 0, width: 900, height: 640)
        let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        guard overFullScreen else {
            return NSWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        }
        // Said as it is made: macOS doesn't take the style in later.
        let panel = OverPanel(contentRect: frame, styleMask: style.union(.nonactivatingPanel), backing: .buffered, defer: false)
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isExcludedFromWindowsMenu = false
        return panel
    }

    private final class OverPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
        // A panel closes on Escape by itself; the page has it first here
        // (see take).
        override func cancelOperation(_ sender: Any?) {}
    }

    fileprivate init(tab: Tab, browser: Browser, group: LittleWindows, space: UUID?, loaded: UUID, overFullScreen: Bool = false) {
        self.tab = tab
        self.group = group
        switcher = group.switcher
        spaces = LittleSpaces(windows: browser.windows, chosen: space)
        self.browser = browser
        self.chosenSpace = space
        self.loadedSpace = loaded
        window = Self.make(overFullScreen: overFullScreen)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = Self.smallest
        window.collectionBehavior = Self.behavior
        if let frame = Self.remembered(in: tab.services.settings) {
            window.setFrame(frame, display: false)
        } else if let screen = Self.screen {
            window.setFrame(Self.aside(window.frame.size, in: screen.visibleFrame), display: false)
        } else {
            window.center()
        }
        window.delegate = self
        let id = tab.id
        opening = spaces.destinations.sink { [weak self] choice in
            if let choice { self?.keep(in: choice) }
            else { self?.keep() }
        }
        window.contentView = NSHostingView(rootView: LittleView(tab: tab, note: note, spaces: spaces)
            .environment(\.searchMotion, tab.services.prefs.motion)
            .overlay {
                TabSwitcherOverlay(
                    switcher: group.switcher, prefs: tab.services.prefs,
                    tab: { [weak group] id in group?.holding(id)?.tab ?? group?.planet?.tabs.first { $0.id == id } },
                    current: id, host: id,
                    pick: { [weak group] in group?.commit(picking: $0) }
                )
            })
        // Back from the page it opened on is back to before it opened: a
        // swipe closes it (see PageView.canLeave).
        tab.leave = tab.firstPageBack.sink { [weak self] in self?.close() }
        tab.localFeedback = feedback
        readout = feedback.sink { [weak note] notice in note?.say(notice.text) }
    }

    /// ⌘[ and ⌘] while the page has the keyboard go to the page first, as
    /// in the browser's window (WindowKeys.pageFirst): an editor outdents
    /// and indents with them. WebKit sends one the page leaves unused back
    /// through the app, and then it is this window's Back or Forward.
    /// Several, as PageView.handed keeps: pressed twice before WebKit
    /// answered, the first came back as a stranger and went to the menu,
    /// which ran Back in the browser's window.
    private var passed: [NSEvent] = []

    fileprivate func pageFirst(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let key = event.charactersIgnoringModifiers, key == "[" || key == "]",
              let page = tab.built, window.firstResponder === page else { return false }
        if let index = passed.firstIndex(where: { PageView.same($0, event) }) {
            passed.remove(at: index)
            return false
        }
        // One the page used never comes back: none older than two seconds.
        passed.removeAll { event.timestamp - $0.timestamp > 2 }
        passed.append(event)
        return true
    }

    /// An arrow bound to a command, while the caret is in a field here, is
    /// the field's. Delivered directly so the menu bar never runs the command
    /// on the window behind (#1734).
    fileprivate func leaveCaretKey(_ event: NSEvent) -> Bool {
        guard let combo = KeyCombo(event: event), combo.movesCaret,
              spaces.shortcuts.customCommand(on: combo) != nil,
              event.window?.firstResponder is NSTextView || tab.typing || tab.built?.inputContext != nil
        else { return false }
        if WindowKeys.deliverCaretKey(event) { return true }
        let stolen = WindowKeys.silenceCaretEquivalents()
        if !stolen.isEmpty { DispatchQueue.main.async { WindowKeys.restoreCaretEquivalents(stolen) } }
        return false
    }

    /// Its keys, before the browser's: ⌃Tab goes to the other small
    /// windows, ⌘O keeps it, Escape and ⌘W close it, and the page's own
    /// commands — copying its address, reloading it, zooming it, back and
    /// forward, previous and next among the small windows — act on this
    /// page, on whatever keys Settings › Shortcuts gives them. Left to the
    /// menus, they acted on the browser's tab, in a window behind this one
    /// or none, and said so there if anywhere. Everything else is the page's.
    func take(_ event: NSEvent) -> Bool {
        // Handle the toggle before spacesKey dismisses the menu on a modified key.
        let combo = KeyCombo(event: event)
        if combo == LittleSpaces.shortcut, spaces.shortcutAvailable,
           !spaces.choices(home: home).others.isEmpty {
            if !event.isARepeat { spaces.toggle() }
            return true
        }
        if spaces.open, spacesKey(event) { return true }
        if let combo {
            let keys = spaces.shortcuts
            if combo == keys.key(for: "tabs.copyAddress") { copy(markdown: false); return true }
            if combo == keys.key(for: "tabs.copyMarkdown") { copy(markdown: true); return true }
            if combo == keys.key(for: "view.reload") { tab.reload(fromOrigin: false); return true }
            if combo == keys.key(for: "view.reloadOrigin") { tab.reload(fromOrigin: true); return true }
            // By the same factor as the browser's window, and remembered
            // for the site the same way (see Tab.magnify).
            if combo == keys.key(for: "view.zoomIn") { tab.magnify(by: 1.1); return true }
            if combo == keys.key(for: "view.zoomOut") { tab.magnify(by: 1 / 1.1); return true }
            if combo == keys.key(for: "view.actualSize") { tab.resetZoom(); return true }
            // An arrow the text system uses moves the caret in this page.
            if combo.movesCaret, tab.typing || tab.built?.inputContext != nil { return false }
            if combo == keys.key(for: SiteDataReload.command) {
                if !event.isARepeat { tab.clearSiteAndReload() }
                return true
            }
            if combo == keys.key(for: "tabs.back") { tab.back(); return true }
            if combo == keys.key(for: "tabs.forward") { tab.forward(); return true }
            if combo == keys.key(for: "tabs.backHistory") {
                if !event.isARepeat { Rewind.show(tab, back: true, in: window) }
                return true
            }
            if combo == keys.key(for: "tabs.forwardHistory") {
                if !event.isARepeat { Rewind.show(tab, back: false, in: window) }
                return true
            }
            // Previous and next tab walk the small windows, not the row
            // in the window behind this one.
            if combo == keys.key(for: "tabs.next") { step(1); return true }
            if combo == keys.key(for: "tabs.previous") { step(-1); return true }
            if let id = Self.pageCommands.first(where: { combo == keys.key(for: $0) }) {
                if !event.isARepeat { run(id) }
                return true
            }
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.shortcutCharacters
        // ⌃Tab, or the key Settings › Shortcuts gave the switcher.
        if let backwards = spaces.shortcuts.recentSwitch(event) {
            // A Tab held down doesn't race through them.
            guard !event.isARepeat else { return true }
            if !switcher.active {
                let browser = tab.services.windows?.front ?? self.browser
                group?.planet = browser
                switcher.partners = browser?.switcherPartners ?? [:]
            }
            switcher.step(fromMoon: tab.id, moons: group?.stacked ?? [],
                          planet: group?.planet?.switcherPlanet ?? [], backwards: backwards)
            return true
        }
        // While the switcher is up, ⌃ and the arrows move through it; any
        // other key puts it away. Escape does nothing else: it would close
        // this window too, on the way out of the switcher.
        if switcher.active {
            if spaces.shortcuts.recentOnly(flags) {
                let direction: TabSwitcher.Direction? = switch event.keyCode {
                case 123: .left
                case 124: .right
                case 125: .down
                case 126: .up
                default: nil
                }
                if let direction {
                    switcher.move(direction)
                    return true
                }
            }
            // ⌃W, ⌃R, ⌃M, ⌃O on the card picked, a moon or a tab, when
            // Settings › Tabs has them on.
            if tab.services.prefs.switcherKeys, let action = TabSwitcher.Action(event), let id = switcher.selectedID {
                guard !event.isARepeat else { return true }
                if let little = group?.holding(id) {
                    little.act(action, in: switcher)
                } else {
                    group?.planet?.act(action, onCard: id, in: switcher)
                }
                return true
            }
            switcher.cancel()
            if event.keyCode == 53 { return true }
        }
        // Escape is a link's way out. A lifted tab is one of yours, and a
        // page's own Escape closing it lost it: ⌘W or the window's button.
        if event.keyCode == 53 && flags.isEmpty && !lifted || key == "w" && flags == .command {
            window.performClose(nil)
            return true
        }
        if key == "o" && flags == .command {
            keep()
            return true
        }
        return false
    }

    /// The rest of the page's commands, which the menus ran on the browser
    /// window's tab behind this one (#2548): ⇧⌘W closed that window with
    /// all its tabs, ⌘P printed its page, ⇧⌘V loaded the clipboard there.
    /// Here they are this page's, from their keys and from the menu bar
    /// (Browser.littleInFront). Find, Duplicate and Float have nowhere to
    /// go in a small window, and do nothing rather than act behind it.
    static let pageCommands = [
        "file.closeWindow", "file.print", "file.savePage", "file.exportPDF",
        "edit.copyCleanLink", "tabs.pasteAndGo", "tabs.mute", "view.reader",
        "view.dusk", "bookmarks.add", "edit.find", "tabs.duplicate", "view.float",
    ]

    /// One of them on this page.
    func run(_ id: String) {
        switch id {
        case "file.closeWindow":
            window.performClose(nil)
        case "file.print":
            guard tab.isWeb else { return NSSound.beep() }
            // A test run has no one to cancel the sheet: which page, said.
            guard !Store.testing else { group?.printed = tab.id; return }
            Browser.printing(tab.web).runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        case "file.savePage":
            browser?.savePage(tab)
        case "file.exportPDF":
            browser?.exportPDF(tab)
        case "edit.copyCleanLink":
            guard let url = tab.address else { return NSSound.beep() }
            CleanLink.copy(url, to: tab.services.clipboard.board)
            note.say("Clean link copied")
        case "tabs.pasteAndGo":
            pasteAndGo()
        case "tabs.mute":
            // An empty handler, not nil: see Tab.discard (#1031).
            tab.web.pauseAllMediaPlayback {}
            tab.services.connections.interacted(with: tab.web)
            note.say("Paused")
        case "view.reader":
            tab.toggleReader()
        case "view.dusk":
            guard let browser, browser.canDusk(tab) else { return NSSound.beep() }
            browser.dusk(!tab.dusked, tab)
        case "bookmarks.add":
            // No card to edit it on here: said, as with the bookmarks door hidden.
            guard let said = browser?.bookmarkWithoutCard(tab) else { return NSSound.beep() }
            note.say(said)
        default:
            NSSound.beep()
        }
    }

    /// ⇧⌘V as in the browser's window: while you type it pastes without
    /// formatting, never loading the clipboard over what you're typing in;
    /// otherwise the place, or a search, in this page.
    private func pasteAndGo() {
        if tab.typing || tab.built?.inputContext != nil || window.firstResponder is NSTextView {
            _ = window.firstResponder?.tryToPerform(#selector(NSTextView.pasteAsPlainText(_:)), with: nil)
            return
        }
        guard let text = tab.services.clipboard.board.string(forType: .string),
              let url = browser?.destination(for: text.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return NSSound.beep() }
        tab.go(to: url)
    }

    /// While the list of other spaces is out: Escape puts it away, the
    /// arrows walk it, Return opens the page in the one marked. Anything
    /// else puts it away and goes on as it would.
    private func spacesKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let ids = spaces.choices(home: home).others.map(\.space)
        guard flags.isEmpty, !ids.isEmpty else { spaces.close(); return false }
        switch event.keyCode {
        case 53:
            spaces.close()
        case 125, 126:
            let step = event.keyCode == 125 ? 1 : -1
            let here = spaces.marked.flatMap { ids.firstIndex(of: $0) }
            let next = here.map { min(max($0 + step, 0), ids.count - 1) } ?? (step > 0 ? 0 : ids.count - 1)
            spaces.marked = ids[next]
        case 36, 76:
            guard let marked = spaces.marked else { spaces.close(); return true }
            spaces.close()
            keep(in: marked)
        default:
            spaces.close()
            return false
        }
        return true
    }

    /// Previous and next tab, while this window has the keys: the other
    /// small windows. One window has nowhere to go, and the row behind
    /// stays where it is either way.
    private func step(_ direction: Int) {
        // In the order they were opened: by their stacking, the one just
        // left is always next, and with three the third is never reached.
        let ids = group?.all.map(\.tab.id) ?? []
        guard ids.count > 1, let here = ids.firstIndex(of: tab.id) else { return }
        let index = ((here + direction) % ids.count + ids.count) % ids.count
        group?.holding(ids[index])?.front()
    }

    /// A letter pressed on this window's card in a switcher (see
    /// TabSwitcher.Action): closed, reloaded, muted, or kept in the row.
    func act(_ action: TabSwitcher.Action, in switcher: TabSwitcher) {
        switch action {
        case .close:
            switcher.remove(tab.id)
            close()
        case .reload:
            tab.reload()
        case .mute:
            tab.toggleMute()
            switcher.redraw()
        case .keep:
            // Going to it in the row: nothing left to switch between here.
            switcher.cancel()
            keep()
        }
    }

    /// Its page's address on the pasteboard, plain or as a Markdown link,
    /// said at the foot of the window as the browser's window says it.
    private func copy(markdown: Bool) {
        guard let url = tab.address else { return }
        let board = tab.services.clipboard.board
        board.clearContents()
        board.setString(markdown ? Browser.markdownLink(Browser.ownTitle(of: tab), url) : url.absoluteString, forType: .string)
        note.say(markdown ? "Link copied" : "Address copied")
    }

    /// Into the browser's row, after the tab on screen (never among the
    /// pins), and in front; the small window goes. The one time a link in
    /// a small window brings the browser's window: the window in front, or
    /// one brought back for it, or the one showing the space chosen for it.
    /// With no window for that space, it isn't kept (see askAgain).
    func keep() {
        guard let browser = destination() else { return askAgain() }
        keep(into: browser)
    }

    /// The space Open in names: the one chosen for it, or else the one
    /// keep() puts it in, the space on screen in the window in front.
    var home: UUID? { spaces.home }

    /// Open in another space, from the menu beside Open in: into a window
    /// showing that space, reopened there with its sign-ins when they
    /// differ (see Browser.receive), as Move to Space does — asked first
    /// when the page has form entries that would be lost.
    func keep(in space: UUID) {
        guard space != home else { return keep() }
        guard tab.services.directory.known[space] != nil else { return }
        let go = { [weak self] in
            guard let self, !self.kept, self.group?.holding(self.tab.id) === self,
                  let browser = self.tab.services.windows?.window(showing: space) else { return }
            self.keep(into: browser)
        }
        guard !tab.shy, tab.store !== tab.services.directory.store(for: space) else { return go() }
        let name = tab.services.directory.known[space]?.name ?? "that Space"
        keeping = tab.unsaved().sink { [weak self] unsaved in
            guard unsaved else { return go() }
            guard let questions = self?.tab.services.windows?.questions else { return }
            let choice = questions.sure("Open in “\(name)”?",
                     detail: "This page has unsaved form entries. It will reopen in “\(name)” with that Space’s sign-ins, so the entries may be lost.",
                     confirm: "Open")
            questions.replies.observe(choice) { $0.sink(receiveValue: go) }
        }
    }

    func keep(into browser: Browser) {
        kept = true
        // In the row, back from the first page goes nowhere, as any tab's.
        tab.leave = nil
        tab.localFeedback = nil
        // Its page out of this window first: closed, the window isn't let
        // go of, and its page stage, still watching the tab, took the page
        // back from the browser's window, which stayed black until another
        // tab was picked (#2477, Open in another space with its own sign-ins).
        window.contentView = nil
        // As a tab moved from another window is: this window's delegate,
        // and this window's space, with its sign-ins.
        browser.receive(tab)
        window.close()
        guard let front = browser.window else { return }
        // Put away in the Dock, it stayed there (#95).
        if front.isMiniaturized { front.deminiaturize(nil) }
        front.makeKeyAndOrderFront(nil)
    }

    /// A page opened in a space chosen for it goes to a window showing that
    /// space, not the one on screen, so it keeps those sign-ins. Nil once
    /// that space is gone, and while spaces are off.
    private func destination() -> Browser? {
        guard let chosenSpace else { return tab.services.windows?.ensureWindow() }
        return tab.services.windows?.window(showing: chosenSpace)
    }

    /// Its space gone, the page goes nowhere else: the panel asks again
    /// which space it opens in, and the small window goes. With spaces off
    /// the space is still there, and the small window stays as it is.
    private func askAgain() {
        guard let chosenSpace, tab.services.directory.known[chosenSpace] == nil, let url = tab.address else { return }
        tab.services.windows?.linkChooser.ask(url, sender: nil)
        window.close()
    }

    /// Stepping away puts the switcher away, and makes this the one ⌃Tab
    /// comes back to first.
    func windowDidResignKey(_ notification: Notification) {
        spaces.close()
        if switcher.home == tab.id { switcher.cancel() }
        guard !kept else { return }
        switcher.left(tab, alive: Set(group?.all.map(\.tab.id) ?? []))
    }

    /// The last place used, given back only while a screen still shows most
    /// of it, as the floating video's is: a screen removed since the last
    /// visit must not strand the next link off screen.
    private static func remembered(in settings: UserDefaults) -> NSRect? {
        guard let text = settings.string(forKey: "little.frame") else { return nil }
        let frame = NSRectFromString(text)
        guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite),
              frame.width >= smallest.width, frame.height >= smallest.height else { return nil }
        return NSScreen.screens.contains {
            let seen = $0.visibleFrame.intersection(frame)
            return !seen.isNull && seen.width * seen.height > 0.6 * frame.width * frame.height
        } ? frame : nil
    }

    /// Where one goes with no place kept: toward the right of the screen,
    /// beside what you were reading rather than over the middle of it, as
    /// Little Arc's (idea 1446). Inside the visible frame, clear of the menu
    /// bar and the Dock, a little in from the edge and a little above the
    /// middle, as center() puts a window; smaller only when the screen is.
    nonisolated static func aside(_ size: NSSize, in visible: NSRect) -> NSRect {
        let inset: CGFloat = 24
        let width = min(size.width, max(visible.width - inset * 2, 0))
        let height = min(size.height, max(visible.height - inset * 2, 0))
        let x = visible.maxX - inset - width
        // A third of the room left over above it, two below, as center() does.
        let y = visible.minY + ((visible.height - height) * 2 / 3).rounded(.down)
        return NSRect(x: x.rounded(.down), y: max(y, visible.minY), width: width, height: height)
    }

    /// The screen a new one opens on: the one with the pointer, where you
    /// are working, as the address field from any app opens on.
    private static var screen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    /// Not in full screen: the screen's whole size, given back to a window
    /// that is not in full screen, covered the menu bar.
    private func rememberFrame() {
        guard !window.styleMask.contains(.fullScreen) else { return }
        tab.services.settings.set(NSStringFromRect(window.frame), forKey: "little.frame")
    }

    func windowDidMove(_ notification: Notification) {
        guard window.isVisible else { return }
        cascaded = false
        rememberFrame()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        cascaded = false
        rememberFrame()
    }

    func windowWillClose(_ notification: Notification) {
        opening = nil
        keeping = nil
        if !cascaded { rememberFrame() }
        // Quitting writes a lifted page back into the row (see
        // Browser.writeSession). Taking it off the list here would forget it.
        if tab.services.windows?.quitting == true { return }
        if switcher.home == tab.id { switcher.cancel() }
        tab.leave = nil
        tab.localFeedback = nil
        let owner = browser
        let from = owner.flatMap { self.space(in: $0) }
        // Out of the list before the session is written, so a closed one
        // isn't put back into the row.
        group?.remove(self)
        // Closed, a lifted tab is a tab closed: ⇧⌘T brings it back.
        if lifted, !kept { owner?.rememberLifted(tab) }
        if !kept { tab.close() }
        // Kept, it is in the row on screen, maybe another space's: the one
        // it came from still forgets it, or a relaunch would bring it twice.
        if let from { owner?.dropLifted(tab, from: from) }
    }
}
