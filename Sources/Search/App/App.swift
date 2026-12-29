import SyncModels
import SwiftUI
import AppKit
import Combine

// A window, a row of titles, and a field. Typing an address gets you a page;
// there is nothing else to learn and nothing else to press.

/// Where the program starts: as the keeper of a pairing with Apple Passwords
/// (AppleKeeper.swift), before anything of the app is made, or as Search.
package enum Start {
    package static func main() {
        if #available(macOS 15.4, *) { AppleKeeper.runIfAsked() }
        SearchApp.main()
    }
}

struct SearchApp: App {
    private let windows: Browsers
    /// The window in front's browser, for the menus (see Windows.swift).
    @StateObject private var front: Front
    /// Your own keys (Settings › Shortcuts): the menus are drawn again when
    /// one changes, and show it.
    @ObservedObject private var shortcuts: ShortcutStore
    /// Only for the File menu's Profile list, once there is a second one.
    @ObservedObject private var profiles: Profiles
    /// Only for History's tabs on your other devices (Sync with iCloud).
    @ObservedObject private var icloud: ICloudSync
    /// Only for Help › Search for iPhone…, for now (IPhoneAsk.swift).
    @StateObject private var iphoneAsk: IPhoneAskWatch
    /// Links from other apps, and the Dock icon.
    @NSApplicationDelegateAdaptor(Links.self) private var links

    /// What the menus act on: the window in front's browser.
    private var browser: Browser { front.browser ?? windows.scene.browser }

    private var markdownTab: Tab? {
        guard !browser.peekInFront, let tab = browser.active, tab.markdown != nil else { return nil }
        return tab
    }

    private func sidebarShortcut(_ id: String) -> String? {
        guard markdownTab != nil, let combo = shortcuts.key(for: id),
              combo == KeyCombo("s") || combo == KeyCombo("s", shift: true) else { return id }
        return nil
    }

    /// A page open on another device, as History's menu lists it.
    @ViewBuilder
    private func elsewhere(_ page: DeviceTabs.Page) -> some View {
        if let url = URL(string: page.url) {
            Button {
                browser.open(url, foreground: true)
            } label: {
                MenuLine(title: page.title.isEmpty ? Address.withoutWWW(page.url) : page.title, icon: browser.pageServices.display.icons.cached(for: url))
            }
        }
    }

    init() {
        let registry = _links.wrappedValue.windows
        windows = registry
        _front = StateObject(wrappedValue: registry.focus)
        _shortcuts = ObservedObject(wrappedValue: registry.shortcuts)
        _profiles = ObservedObject(wrappedValue: registry.directory.profiles)
        _icloud = ObservedObject(wrappedValue: registry.synchronization.cloud)
        _iphoneAsk = StateObject(wrappedValue: IPhoneAskWatch(store: registry.preferences.store, notifications: .default))

        // AppKit's guess at password fields (#1458): every time a native
        // field takes the keyboard (the address field, ⌘L, ⌘T…), it walks
        // the window's key views back from it, and through SwiftUI that is
        // a walk over every view in the window — the column with all its
        // tabs and folders. On a full window it held the main thread at
        // 100% for tens of seconds. Search fills its own passwords in
        // pages; its own fields aren't sign-in forms. Registered, so kept
        // in memory only: a `defaults write` still wins.
        UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicsEnabled": false])
        // Settings › General › Start with a fresh window: the files are cut
        // down before any window reads its row from them.
        let settings = registry.preferences.store
        if settings.bool(forKey: Preferences.freshKey) {
            registry.startFresh(spaces: registry.directory.allSpaces(), settings: settings)
        }
    }

    var body: some Scene {
        let _ = windows.draws.count("app")
        // Where you left it, at the size you left it. SwiftUI saves a
        // window's frame under its id and puts it back before the window
        // first shows; set by hand once the window was up, it showed at the
        // default size first and then jumped (#202). The id is the name the
        // frame has always been kept under. A test run keeps its own: the
        // name lives in the app's standard defaults, which every copy
        // shares, and a probe resized for a test once changed the size the
        // real window came back at. The other windows' frames are in
        // windows.json (see Windows.swift).
        Window("Search", id: Browsers.sceneID) {
            SceneRoot(slot: windows.scene)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        // No event from outside is SwiftUI's to route to this window: a
        // page handed off from an iPhone, or a file opened from the Finder,
        // had SwiftUI close the window before opening it again for the
        // event (AppWindowsController.activateWindowForExternalEvent). The
        // close counted as yours: with other windows open, its tabs all
        // went; alone, it left full screen (ideas 1247, 1173). Links takes
        // them all itself (application(_:continue:), (_:open:), the URL
        // Apple Event). `python3 Tests/handoff_scene.py`
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(replacing: .newItem) {
                // Another window, with tabs of its own (see Windows.swift).
                Button("New Window") { windows.newWindow() }
                    .shortcut(shortcuts, "file.newWindow")
                // The profiles, once there is more than one (see Profiles.swift):
                // each one's window, brought forward or opened.
                if profiles.several {
                    Menu("Profile") {
                        ForEach(profiles.list) { profile in
                            Button(profile.id == browser.profileID ? "\(profile.name) ✓" : profile.name) {
                                windows.open(profile: profile.id)
                            }
                        }
                        Divider()
                        Button("New Profile…") { ProfileMenu.askNew(in: browser.windows) }
                        Button("Manage Profiles…") { ProfileMenu.manage(in: browser) }
                    }
                }
                Button("New Tab") { browser.launch() }
                    .shortcut(shortcuts, "file.newTab")
                Button("New Private Tab") { browser.newShyTab() }
                    .shortcut(shortcuts, "file.newPrivateTab")
                Button(browser.reopenTitle) { browser.reopen() }
                    .shortcut(shortcuts, "file.reopen")
                Divider()
                Button("Open Address…") { browser.edit() }
                    .shortcut(shortcuts, "file.openAddress")
                // A page, PDF or picture on this Mac, as Safari's File ›
                // Open File… (idea 755).
                Button("Open File…") { browser.openFile() }
                    .shortcut(shortcuts, "file.openFile")
                Divider()
                // Another browser's bookmarks, history, passwords and the
                // rest, as Safari's File › Import From: the one sheet every
                // other way in opens too.
                Button("Bring Things Over…") { browser.bringingIn = "" }
                    .shortcut(shortcuts, "file.import")
                // Every space, its pins and its tabs, to a file any browser
                // imports, or Search's own (SpacesExport.swift).
                Button("Export Spaces…") { browser.exportSpaces() }
                    .shortcut(shortcuts, "file.exportSpaces")
                // The profile's bookmarks, to the file every browser
                // imports (BookmarksExport.swift).
                Button("Export Bookmarks…") { browser.exportBookmarks() }
                    .shortcut(shortcuts, "file.exportBookmarks")
                // The profile's history, as Safari's history file, which
                // Bring Things Over reads back (HistoryExport.swift).
                Button("Export History…") { browser.exportHistory() }
                    .shortcut(shortcuts, "file.exportHistory")
                Divider()
                Button("Close Tab") { browser.closeFront() }
                    .shortcut(shortcuts, "file.closeTab")
                Button("Close Window") { browser.closeWindow() }
                    .shortcut(shortcuts, "file.closeWindow")
                // A coding agent connected (AgentControl): Stop, one click away.
                StopAgentMenuItem(agents: browser.automation.agents, shortcuts: shortcuts)
            }
            CommandGroup(replacing: .printItem) {
                if let tab = markdownTab {
                    Button("Save") { tab.saveMarkdown() }
                        .keyboardShortcut("s")
                    Button("Save As…") { tab.saveMarkdown(as: true) }
                        .keyboardShortcut("s", modifiers: [.command, .shift])
                    Divider()
                }
                Button("Share…") { browser.share() }
                    .shortcut(shortcuts, "file.share")
                    .disabled(!(browser.active?.isWeb ?? false))
                Button("Save Page As…") { browser.savePage() }
                    .shortcut(shortcuts, "file.savePage")
                    .disabled(!(browser.active?.isWeb ?? false))
                Button("Export as PDF…") { browser.exportPDF() }
                    .shortcut(shortcuts, "file.exportPDF")
                    .disabled(!(browser.active?.isWeb ?? false))
                Button("Print…") { browser.printPage() }
                    .shortcut(shortcuts, "file.print")
                    .disabled(!(browser.active?.isWeb ?? false))
            }
            CommandGroup(after: .pasteboard) {
                // As Safari's: what ⇧⌘V already does while you type, said
                // in the menu (idea 814).
                Button("Paste and Match Style") { Browser.pasteMatchingStyle() }
                    .shortcut(shortcuts, "edit.pasteMatchStyle")
                Button("Copy Clean Link") { browser.copyCleanLink() }
                    .shortcut(shortcuts, "edit.copyCleanLink")
                    .disabled(browser.active?.isBlank ?? true)
                Divider()
                Button("Find on Page…") { browser.openFind() }
                    .shortcut(shortcuts, "edit.find")
                    // On the Settings tab, ⌘F finds a setting.
                    .disabled(!(browser.tabInFront?.isWeb ?? false) && browser.tabInFront?.page?.kind != .settings)
                Button("Find Next") { browser.look(forward: true) }
                    .shortcut(shortcuts, "edit.findNext")
                    .disabled(!browser.finding)
                Button("Find Previous") { browser.look(forward: false) }
                    .shortcut(shortcuts, "edit.findPrevious")
                    .disabled(!browser.finding)
                Divider()
                // As in Safari: each follows the Mac until switched here
                // (see Substitutions.swift).
                Menu("Substitutions") {
                    Button("Show Substitutions") { Substitution.showPanel() }
                    Divider()
                    ForEach(Substitution.allCases, id: \.self) { kind in
                        Toggle(kind.title, isOn: Binding(
                            get: { browser.substitutes(kind) },
                            set: { _ in browser.toggleSubstitution(kind) }
                        ))
                    }
                }
                // Moved here from Settings, as Safari has it: every page,
                // open or to come (Preferences.switchWebKit).
                Menu("Spelling and Grammar") {
                    Toggle("Correct Spelling Automatically", isOn: Binding(
                        get: { browser.prefs.autocorrect },
                        set: { browser.prefs.autocorrect = $0 }
                    ))
                    // Off unless switched on here, whatever the Mac says.
                    Toggle("Show Inline Predictions", isOn: Binding(
                        get: { browser.prefs.inlinePredictions },
                        set: { browser.prefs.inlinePredictions = $0 }
                    ))
                }
            }
            CommandGroup(replacing: .toolbar) {
                if let document = markdownTab?.markdown {
                    MarkdownEditMenu(document: document)
                }
                Toggle("Show Tabs in Sidebar", isOn: Binding(
                    get: { browser.prefs.sidebar },
                    set: { _ in browser.toggleSidebar() }
                ))
                .shortcut(shortcuts, sidebarShortcut("view.sidebar"))
                // Folded away, not moved (see Fold.swift) — the column, or the
                // strip across the top.
                Button(browser.foldTitle) { browser.toggleFold() }
                    .shortcut(shortcuts, sidebarShortcut("view.fold"))
                Toggle("Show Toolbar", isOn: Binding(
                    get: { browser.prefs.toolbar },
                    set: { _ in browser.prefs.toggleToolbar() }
                ))
                .shortcut(shortcuts, "view.toolbar")
                .disabled(!browser.prefs.sidebar)
                Button("Extensions") { browser.toggleExtensionsMenu() }
                    .shortcut(shortcuts, Command.extensions)
                Button("Toggle Dark Mode") { browser.prefs.toggleLook() }
                    .shortcut(shortcuts, "view.look")
                Picker("Tabs Wear", selection: Binding(
                    get: { browser.prefs.glyph },
                    set: { browser.prefs.glyph = $0 }
                )) {
                    ForEach(Glyph.allCases) { glyph in
                        Text(glyph.title).tag(glyph)
                    }
                }
                Toggle("Show Tab Memory on Hover", isOn: Binding(
                    get: { browser.prefs.showsTabMemory },
                    set: { browser.prefs.showsTabMemory = $0 }
                ))
                // Every group of the space on screen, folded or opened at once.
                Button("Fold All Groups") { browser.foldAllGroups(true) }
                    .shortcut(shortcuts, "view.foldGroups")
                    .disabled(!browser.canFoldAllGroups)
                Button("Unfold All Groups") { browser.foldAllGroups(false) }
                    .shortcut(shortcuts, "view.unfoldGroups")
                    .disabled(!browser.canUnfoldAllGroups)
                Divider()
                Button("Reload Page") { browser.reload() }
                    .shortcut(shortcuts, "view.reload")
                Button("Reload Page From Origin") { browser.reload(fromOrigin: true) }
                    .shortcut(shortcuts, "view.reloadOrigin")
                Button(SiteDataReload.title) { browser.clearSiteAndReload() }
                    .shortcut(shortcuts, SiteDataReload.command)
                    .disabled(!browser.canClearSiteAndReload)
                Button("Reading Mode") { browser.toggleReader() }
                    .shortcut(shortcuts, "view.reader")
                Button("Float Video") { browser.toggleFloat() }
                    .shortcut(shortcuts, "view.float")
                // Websites in the side panel, only once they are on
                // (Settings › General).
                if browser.prefs.sitesInPanel {
                    Menu("Side Panel") {
                        Button(browser.sidePanelShown ? "Close Side Panel" : "Show Side Panel") { browser.toggleSitePanel() }
                            .shortcut(shortcuts, "view.sitePanel")
                        Divider()
                        ForEach(PanelSites.offered, id: \.name) { site in
                            Button(site.name) { browser.showSiteInPanel(site.url, resuming: true) }
                        }
                        // Your own, kept with the page you're on (#2681).
                        if !browser.prefs.panelOwnSites.isEmpty {
                            Divider()
                            ForEach(browser.prefs.panelOwnSites, id: \.url) { site in
                                Button(site.name) { browser.showSiteInPanel(site.url, resuming: true) }
                            }
                        }
                        Divider()
                        Button("This Page") { if let tab = browser.active { browser.openInSidePanel(tab) } }
                            .disabled(!(browser.active?.isWeb ?? false) || (browser.active?.shy ?? true))
                        Button("Keep This Page in Side Panel") { browser.keepInPanel() }
                            .disabled(!browser.canKeepInPanel)
                        if let mine = browser.panelOwnSite {
                            Button("Remove \(mine.name) from Side Panel") { browser.removeFromPanel(mine) }
                        }
                    }
                }
                // Dark pages, only once they are on (Settings › Appearance).
                if browser.prefs.darkensPages {
                    Divider()
                    Toggle("Darken This Site", isOn: Binding(
                        get: { browser.active?.dusked ?? false },
                        set: { _ in browser.toggleDusk() }
                    ))
                    .shortcut(shortcuts, "view.dusk")
                    .disabled(!browser.canDusk)
                    Toggle("Pause Darkening", isOn: Binding(
                        get: { browser.pageServices.display.appearance.paused },
                        set: { _ in browser.pauseDusk() }
                    ))
                    .shortcut(shortcuts, "view.duskPause")
                }
                // The AI add-on's, only once it is on (Settings › AI).
                if browser.prefs.ai {
                    Divider()
                    Button("Summarize Page") { browser.summarizePage() }
                        .shortcut(shortcuts, "view.summarize")
                        .disabled(!(browser.active?.isWeb ?? false))
                    Button("Ask About This Page…") { browser.askAboutPage() }
                        .shortcut(shortcuts, "view.ask")
                        .disabled(!(browser.active?.isWeb ?? false))
                }
                Divider()
                // Only once it is on (Settings › Browsing › Pages).
                if browser.prefs.capturesPages {
                    Button("Capture…") { browser.toggleSnap() }
                        .shortcut(shortcuts, "view.capture")
                        .disabled(!(browser.active?.isWeb ?? false))
                }
                Button("Hide Elements…") { browser.toggleHiding() }
                    .shortcut(shortcuts, "view.hide")
                Button("Hidden on This Site…") { browser.reviewing.toggle() }
                    .shortcut(shortcuts, "view.hidden")
                // Only once it is on (Settings › Browsing › Pages).
                if browser.prefs.sitesStyles {
                    Button("Edit Site Style…") { browser.editSiteStyle() }
                        .shortcut(shortcuts, "view.style")
                        .disabled(!(browser.active?.isWeb ?? false) || browser.active?.shy == true)
                }
                Divider()
                Button("Zoom In") { browser.zoom(by: 1.1) }
                    .shortcut(shortcuts, "view.zoomIn")
                Button("Zoom Out") { browser.zoom(by: 1 / 1.1) }
                    .shortcut(shortcuts, "view.zoomOut")
                Button(browser.prefs.actualSizeTitle) { browser.resetZoom() }
                    .shortcut(shortcuts, "view.actualSize")
                Divider()
                // The same choice as Settings › About › Developer › Inspect
                // with, for switching on the go. Picking one swaps the
                // inspector on the page too.
                let packages = browser.pageServices.loading.packages
                if let package = packages.inspectingPrimary {
                    Picker("Inspect with", selection: Binding(
                        get: { packages.prefersWebInspector ? "web" : package.offer.id },
                        set: { chosen in
                            let web = chosen == "web"
                            // Swapped only where one is up: choosing doesn't
                            // open an inspector on a page that had none.
                            let page = browser.active.flatMap { $0.isWeb ? $0.built : nil }
                            let wasOpen = page.map { Browser.webInspectorOpen(on: $0) || packages.packageOpen(on: $0) } ?? false
                            packages.prefersWebInspector = web
                            if let page, wasOpen {
                                if web { browser.showWebInspector(on: page) }
                                else { packages.open("devtools", in: browser) }
                            }
                        }
                    )) {
                        Text("Web Inspector").tag("web")
                        Text(package.offer.name).tag(package.offer.id)
                    }
                }
                // The Web Inspector, on the keys Chrome and Arc use (see Inspector.swift).
                // A developer tools package that inspects, when it is the one
                // View › Developer uses, takes these three keys; Web
                // Inspector stays here without them (DevToolsPackages.swift).
                let taken = packages.takenKeys
                Button("Web Inspector") { browser.toggleWebInspector() }
                    .shortcut(shortcuts, taken["devtools"] == nil ? "view.inspector" : nil)
                Button("JavaScript Console") { browser.showWebConsole() }
                    .shortcut(shortcuts, taken["console"] == nil ? "view.console" : nil)
                Button("Inspect Element") { browser.inspectWebElement() }
                    .shortcut(shortcuts, taken["pick"] == nil ? "view.inspect" : nil)
                Button("Developer Mode") { browser.toggleDeveloperMode() }
                    .shortcut(shortcuts, "view.developerMode")
                    .disabled(DevMode.host(of: browser.active?.pageAddress) == nil)
                // Only with a developer tools package installed (Settings ›
                // About › Developer, see DevToolsPackages.swift).
                if let package = packages.primary, packages.usable(package.offer.id) {
                    Menu("Developer") {
                        ForEach(package.offer.menu, id: \.self) { item in
                            Button(item.title) { packages.open(item.id, in: browser) }
                                .shortcut(shortcuts, taken[item.id])
                        }
                    }
                    .disabled(!(browser.active?.isWeb ?? false) || browser.active?.page != nil)
                }
                // The system's own item, which replacing the toolbar group
                // above took with it: ⌃⌘F did nothing (#1176). The key is
                // the Mac's, never offered in Settings › Shortcuts.
                Divider()
                Button(browser.fullScreen ? "Exit Full Screen" : "Enter Full Screen") {
                    (NSApp.keyWindow ?? browser.window)?.toggleFullScreen(nil)
                }
                .keyboardShortcut("f", modifiers: [.control, .command])
            }
            CommandMenu("Tabs") {
                Button("Back") { browser.back() }
                    .shortcut(shortcuts, "tabs.back")
                    .disabled(browser.active?.canGoBack != true)
                Button("Forward") { browser.forward() }
                    .shortcut(shortcuts, "tabs.forward")
                    .disabled(browser.active?.canGoForward != true)
                Divider()
                Button("Next Tab") { browser.step(1) }
                    .shortcut(shortcuts, "tabs.next")
                Button("Previous Tab") { browser.step(-1) }
                    .shortcut(shortcuts, "tabs.previous")
                Button("Previous Visited Tab") { browser.jumpTab(back: true) }
                    .shortcut(shortcuts, "tabs.visitedBack")
                Button("Next Visited Tab") { browser.jumpTab(back: false) }
                    .shortcut(shortcuts, "tabs.visitedForward")
                Button("Search Tabs…") { browser.summon() }
                    .shortcut(shortcuts, "tabs.search")
                Divider()
                if browser.prefs.splitView {
                    // The same key puts a pair apart: on a pair, the item
                    // says so, and the one below it without a key goes.
                    Button(browser.activeSplit == nil || browser.pickedSplit != nil ? "Split Current Page" : "Separate Split Tabs") {
                        browser.splitKey()
                    }
                        .shortcut(shortcuts, "tabs.split")
                        .disabled(browser.active == nil || browser.active?.bench == true)
                    // On a split with room: one more page, empty, beside
                    // the one with the keys (up to four).
                    if browser.activeSplit != nil {
                        Button("Add Page to Split View") { browser.addPaneToSplit() }
                            .shortcut(shortcuts, "tabs.addPane")
                            .disabled(!browser.canAddPane)
                    }
                    Button("Focus Left Page") { browser.focusPane(onLeft: true) }
                        .shortcut(shortcuts, "tabs.focusLeftPane")
                        .disabled(browser.activeSplit == nil)
                    Button("Focus Right Page") { browser.focusPane(onLeft: false) }
                        .shortcut(shortcuts, "tabs.focusRightPane")
                        .disabled(browser.activeSplit == nil)
                    Button("Swap Pages") { browser.swapSplit() }
                        .shortcut(shortcuts, "tabs.swapSplit")
                        .disabled(browser.activeSplit == nil)
                    if browser.activeSplit == nil || browser.pickedSplit != nil {
                        Button("Separate Split Tabs") {
                            if let tab = browser.active { browser.detachSplit(tab) }
                        }
                        .shortcut(shortcuts, "tabs.separateSplit")
                        .disabled(browser.activeSplit == nil)
                    }
                    Button((browser.activeSplit?.tabs.count ?? 2) > 2 ? "Close All Pages" : "Close Both Pages") { browser.closeSplit() }
                        .disabled(browser.activeSplit == nil)
                    Divider()
                }
                if let tab = browser.active {
                    let rows = browser.prefs.showsPinRows
                    // Several picked with the tab in front: all of them, as
                    // their right-click menu does (#1692).
                    let targets = browser.pinTargets()
                    if tab.pin == nil, targets.count > 1 {
                        Button("Pin \(targets.count) Tabs") { for each in targets { browser.pin(each) } }
                            .shortcut(shortcuts, "tabs.pin")
                        if rows {
                            Button("Pin \(targets.count) Tabs as Rows") { for each in targets { browser.pin(each, listed: true) } }
                                .shortcut(shortcuts, "tabs.pinRow")
                        }
                    } else if tab.pin == nil {
                        Button("Pin Tab") { browser.pin(tab) }
                            .shortcut(shortcuts, "tabs.pin")
                            .disabled(!tab.isWeb || tab.shy)
                        if rows {
                            Button("Pin Tab as Row") { browser.pin(tab, listed: true) }
                                .shortcut(shortcuts, "tabs.pinRow")
                                .disabled(!tab.isWeb || tab.shy)
                        }
                    } else {
                        if rows {
                            Button(tab.listed ? "Show Pin as Square" : "Show Pin as Row") { browser.setListed(tab, !tab.listed) }
                        }
                        if !(rows && tab.listed) {
                            Button("Change Letter") { browser.editLetter(tab) }
                        }
                        Button("Back to Pinned Page") { browser.goHome(tab) }
                            .shortcut(shortcuts, "tabs.pinHome")
                            .disabled(!tab.awayFromPin)
                        Button("Unpin Tab") { browser.unpin(tab) }
                            .shortcut(shortcuts, rows && tab.listed ? "tabs.pinRow" : "tabs.pin")
                    }
                }
                Button("Rename Tab") { if let tab = browser.active { browser.beginTabRename(tab) } }
                    .shortcut(shortcuts, "tabs.rename")
                    .disabled(browser.active == nil)
                Button("Duplicate Tab") { browser.duplicate() }
                    .shortcut(shortcuts, "tabs.duplicate")
                    .disabled(!(browser.active?.isWeb ?? false))
                // Only with small windows turned on in Settings › General:
                // someone who never asked for them never sees them.
                if browser.prefs.littleLinks {
                    Button("Open in Small Window") {
                        if let tab = browser.active { browser.openInLittleWindow(tab) }
                    }
                        .disabled(!(browser.active.map(browser.liftable) ?? false))
                }
                Button("Copy Address") { browser.copyAddress() }
                    .shortcut(shortcuts, "tabs.copyAddress")
                    .disabled(!browser.copyAddressUsesSelection && !(browser.active?.isWeb ?? false))
                Button("Copy as Markdown Link") { browser.copyMarkdownLink() }
                    .shortcut(shortcuts, "tabs.copyMarkdown")
                    .disabled(!(browser.active?.isWeb ?? false))
                Button("Paste and Go") { browser.pasteAndGo() }
                    .shortcut(shortcuts, "tabs.pasteAndGo")
                Divider()
                Button("Close Other Tabs") { if let tab = browser.active { browser.closeOthers(but: tab) } }
                    .shortcut(shortcuts, "tabs.closeOthers")
                    .disabled(browser.tabs.count < 2)
                Button(browser.prefs.sidebar ? "Close Tabs Above" : "Close Tabs to the Left") {
                    if let tab = browser.active { browser.closeTabsAbove(tab) }
                }
                .shortcut(shortcuts, "tabs.closeAbove")
                .disabled(browser.active.map { browser.tabsAbove($0).isEmpty } ?? true)
                Button(browser.prefs.sidebar ? "Close Tabs Below" : "Close Tabs to the Right") {
                    if let tab = browser.active { browser.closeTabsBelow(tab) }
                }
                .shortcut(shortcuts, "tabs.closeBelow")
                .disabled(browser.active.map { browser.tabsBelow($0).isEmpty } ?? true)
                // The right-click menu's Put to Sleep, for the tab in front,
                // where App Shortcuts and Settings › Shortcuts can reach it
                // (#1729). Why a tab stays awake is said when it's chosen.
                Button("Put Tab to Sleep") { browser.sleepFront() }
                    .shortcut(shortcuts, "tabs.sleep")
                    .disabled(!(browser.active?.isWeb ?? false) || browser.activeSplit != nil)
                Button("Stop Sound in Tab") { browser.pauseMedia() }
                    .shortcut(shortcuts, "tabs.mute")
            }
            CommandMenu("Bookmarks") {
                Button(browser.pageKept ? "Edit Bookmark\u{2026}" : "Add This Page") { browser.bookmarkCurrent() }
                    .shortcut(shortcuts, "bookmarks.add")
                    .disabled(!(browser.active?.isWeb ?? false))
                Button("Bookmark All Tabs…") { browser.bookmarkAllTabs(asking: browser.windows.questions.bookmarkTabs) }
                    .disabled(!browser.canBookmarkAllTabs)
                if browser.prefs.homeTiles {
                    // Settings › Site tiles on a new tab (HomeTiles.swift).
                    Button("Add This Page to New Tabs") { browser.active.map { browser.addTile(from: $0) } }
                        .disabled(!(browser.active.map(browser.offersTile) ?? false))
                }
                Button("Show Bookmarks…") { browser.bookmarking = true }
                    .shortcut(shortcuts, "bookmarks.show")
                Toggle("Show Bookmarks Bar", isOn: Binding(
                    get: { browser.prefs.bookmarksBar },
                    set: { on in withAnimation(browser.prefs.motion.glide) { browser.prefs.bookmarksBar = on } }
                ))
                .shortcut(shortcuts, "bookmarks.bar")
                // The bookmarks themselves follow, put in by AppKit (see
                // BookmarkMenu in Bookmarks.swift).
            }
            CommandMenu("History") {
                Section("Recently Visited") {
                    RecentlyVisited(browser: browser, menu: browser.recentMenu)
                }
                if !browser.ghosts.isEmpty || !browser.recentlyClosedWindows.isEmpty {
                    Section("Recently Closed") {
                        ForEach(browser.recentlyClosedWindows.prefix(10)) { entry in
                            Button {
                                browser.restoreClosedWindow(entry.id)
                            } label: {
                                Text("Multiple Tabs (\(entry.tabCount))")
                            }
                        }
                        ForEach(browser.recentlyClosed.prefix(10)) { ghost in
                            Button {
                                browser.reopen(ghost)
                            } label: {
                                MenuLine(title: browser.closedTitle(for: ghost), icon: browser.pageServices.display.icons.cached(for: ghost.url))
                            }
                        }
                    }
                }
                // As Safari's iCloud Tabs: what is open on your iPhone and
                // other Macs, a menu each, opened here only when picked.
                if icloud.on, !icloud.devices.isEmpty {
                    Section("Tabs on Your Other Devices") {
                        ForEach(icloud.devices, id: \.id) { device in
                            // Its tab groups first, a menu each, as they
                            // are on that device (idea 1093), then the rest.
                            Menu(ICloudSync.title(device.tabs)) {
                                ForEach(Array(device.tabs.sections.enumerated()), id: \.offset) { _, section in
                                    if let group = section.group {
                                        Menu(group.name.isEmpty ? "Group" : group.name) {
                                            ForEach(section.pages, id: \.self) { page in elsewhere(page) }
                                            if browser.prefs.usesTabGroups {
                                                Divider()
                                                Button("Open All in Tab Group") {
                                                    let urls = section.pages.compactMap { URL(string: $0.url) }
                                                    if let id = browser.openInTabGroup(urls, named: group.name), let colour = group.colour {
                                                        browser.setTabGroupColour(id, to: colour)
                                                    }
                                                }
                                            }
                                        }
                                    } else {
                                        ForEach(section.pages, id: \.self) { page in elsewhere(page) }
                                    }
                                }
                            }
                        }
                    }
                }
                Divider()
                Button("Show History…") { browser.recalling = true }
                    .shortcut(shortcuts, "history.show")
                Button("Downloads…") { browser.showDownloads() }
                    .shortcut(shortcuts, "history.downloads")
                // Only while tabs close by themselves (Closing.swift).
                if browser.prefs.tabLife != .never {
                    Button("Archived Tabs…") { browser.archiving = true }
                        .shortcut(shortcuts, "history.archive")
                }
                Divider()
                Button("Clear Browsing Data…") { browser.clearBrowsingData() }
                    .shortcut(shortcuts, "history.clearData")
                Button("Clear History…") { browser.clearBrowsingData() }
                    .shortcut(shortcuts, "history.clear")
            }
            // Search › About Search, our own window with a What's New button
            // (About.swift); then Check for Updates…, as in any Mac app, and
            // What's New…, this version's card again (idea 968).
            CommandGroup(replacing: .appInfo) {
                Button("About Search") { windows.about.show() }
                UpdateMenuItem(updater: windows.updater)
                Button("What's New…") { WhatsNew.showAgain(in: browser) }
                    .disabled(WhatsNew.current == nil)
            }
            CommandGroup(after: .appSettings) {
                Button("Settings…") { browser.tuning = true }
                    .shortcut(shortcuts, "app.settings")
                Button("Welcome…") { browser.welcoming = true }
                    .shortcut(shortcuts, "app.welcome")
                Button("Passwords…") { browser.managing = true }
                    .shortcut(shortcuts, "app.passwords")
            }
            QuitAndHelp(browser: browser, pinless: browser.pinless,
                        offersPinless: browser.prefs.tabsOutPinless || browser.pinless, iphoneAsk: iphoneAsk.open)
        }
    }
}

/// Window always-on-top toggle, Quit Search (which can ask first in
/// Settings › General), and Help. One value, because a scene's commands take
/// at most ten.
private struct QuitAndHelp: Commands {
    /// The window in front's browser. Not observed: the menu would be built
    /// again on every change of it, as the other menu toggles aren't.
    let browser: Browser
    /// Whether the window in front leaves its pins out: passed as a value,
    /// so Show or Hide Pins is said again when it changes (Pinless.swift).
    let pinless: Bool
    /// Show or Hide Pins is offered only with Settings › Tabs › Tabs dragged
    /// out open in a window without pins on, or in a window already without
    /// them: nobody who never turned it on sees it.
    let offersPinless: Bool
    /// Whether Help offers Search for iPhone… (IPhoneAsk.swift).
    let iphoneAsk: Bool

    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Toggle("Keep Window on Top", isOn: Binding(
                get: { browser.alwaysOnTop },
                set: { browser.alwaysOnTop = $0 }
            ))
            .shortcut(browser.windowTools.shortcuts, "view.alwaysOnTop")
            .disabled(browser.fullScreen)
            // This window's alone: the pins stay in the others.
            if offersPinless {
                Button(Browser.pinlessTitle(pinless)) { browser.togglePinless() }
                    .disabled(!browser.regularWindow)
            }
        }
        CommandGroup(replacing: .appTermination) {
            Button("Quit Search") {
                if browser.windows.quitConfirmation.shouldQuit(activeDownloads: browser.fetches.activeCount) {
                    NSApp.terminate(nil)
                }
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        CommandGroup(replacing: .help) {
            Button("Send Feedback…") { Links.writeFeedback(in: browser.windows) }
            Button("Search Website") { Links.openWebsite(in: browser.windows) }
            // For now, until the iPhone beta opens (IPhoneAsk.swift).
            if iphoneAsk {
                Button(IPhoneAsk.menuTitle) { browser.windows.frontBrowser.iphoneAsking = true }
            }
        }
    }
}

/// A page, as a line in a menu: its icon if one is known, and its name.
private struct MenuLine: View {
    let title: String
    let icon: NSImage?

    var body: some View {
        if let icon {
            Label {
                Text(title)
            } icon: {
                Image(nsImage: MenuLine.small(icon))
            }
        } else {
            Text(title)
        }
    }

    /// The cached icon is sixty-four points across; a menu wants sixteen.
    private static func small(_ icon: NSImage) -> NSImage {
        let copy = icon.copy() as! NSImage
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}

/// Observes `WindowRoom` only while a floating/window-centred child is mounted.
private struct ActiveWindowWidth<Content: View>: View {
    @ObservedObject var windowRoom: WindowRoom
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        content(windowRoom.size.width)
    }
}

/// Bridges `WindowRoom` width updates into `observedWidth` only when `active` is true,
/// keeping the publisher type-checking out of `ContentView.body`.
private struct WidthBridge: View {
    let active: Bool
    let windowRoom: WindowRoom
    @Binding var width: CGFloat

    var body: some View {
        Color.clear
            .onChange(of: active) { _, now in
                width = now ? windowRoom.size.width : 0
            }
            .onReceive(publisher) { newWidth in
                width = newWidth
            }
    }

    private var publisher: AnyPublisher<CGFloat, Never> {
        active
            ? windowRoom.$size.map(\.width).removeDuplicates().eraseToAnyPublisher()
            : Empty<CGFloat, Never>().eraseToAnyPublisher()
    }
}

struct ContentView: View {
    private var uiMotion: Motion { browser.prefs.motion }
    @ObservedObject var browser: Browser

    /// Its window, held weakly: the window holds this view's state, and
    /// held strongly back, a window closed for good was never freed.
    @State private var held = WindowMount()
    @State private var mounts = WindowSetup.Mounts()
    private var window: NSWindow? { held.window }
    @State private var resting: RestingLights?
    /// The room the page leaves for the column and the strip, set without
    /// animation (see `make(room:after:)`); nil only before the window is up.
    @State private var room: CGSize?
    /// The card's gap on the far side and along the bottom the page is laid
    /// out to leave, set with `room` and like it never animated; nil
    /// follows `farGap`.
    @State private var farRoom: CGFloat?
    @State private var roomTicket = 0
    /// The chrome last laid out, kept for live reflow's icon-only turn: the
    /// page takes its new room in one step when the turn starts.
    @State private var paintedChrome: CGSize?
    @Environment(\.displayScale) private var displayScale
    @State private var immersionRevision = 0
    /// Shared window size reference; never observed by ContentView directly so
    /// resizing/maximizing does not rebuild the browser tree on every frame.
    @State private var windowRoom = WindowRoom()
    /// Populated only while a side panel or SpacesSpread is active.
    @State private var observedWidth: CGFloat = 0
    /// The column's and the side panel's widths while their edges are held.
    @StateObject private var edges = HeldEdges()


    /// The window: room at the top, one stage for the page, and the row when
    /// there is one.
    private var window_: some View {
        ZStack(alignment: sideOnRight ? .topTrailing : .topLeading) {
            // Black while a page has the screen, so the frame of our own window
            // that survives the transition is not a white band across the top.
            // With the tabs down the side, the ground the page's card and the
            // column sit on (see CardEdge).
            if fullscreenTab != nil {
                Color.black
            } else if browser.glassy {
                GlassGround(prefs: browser.prefs, look: browser.wash, mix: browser.spaceMotion.washMix,
                            glass: browser.panePresentation.glass)
            } else if browser.homeCanShow {
                // Going between a space on its blank tab and one that isn't,
                // the one ground giving way to the other with the rows.
                HomeBlend(mix: browser.spaceMotion.washMix, atRest: browser.homeBehindChrome) {
                    cards ? Palette.frame : Palette.ground
                } home: {
                    HomeBackground(images: browser.prefs.homeImages, theme: browser.prefs.homeTheme, tuning: browser.prefs.homeTuning,
                                   image: browser.prefs.homeThemeImage)
                }
            } else {
                cards ? Palette.frame : Palette.ground
            }
            // As cards, the column, the bookmarks bar and the gaps around the
            // page share that ground, so the space's colour washes all of it
            // alike. Edge to edge the column and the strip bring their own.
            // None over the Home background (chromeWash).
            if cards && !browser.glassy { SpaceWash(look: browser.chromeWash, mix: browser.spaceMotion.washMix) }

            // One stage, always. It starts beside the column and under the
            // strip, not behind them — a page sliding beneath floating chrome
            // is a browser showing off, and it costs a compositing pass.
            //
            // When the column or the strip comes or goes, the page slides with
            // it and is resized once, not on every frame of the slide: laid out
            // again thirty times a second, the page juddered along its right
            // edge and overshot the window with the spring (see `room`).
            //
            // With the tabs down the side the page is a card on the window's
            // ground: a gap on the far side and along the bottom here, at the
            // top and on the column's side in the room (see chrome). Two pages
            // side by side are a card each (see PaneStage).
            //
            // The card itself — its clip, ground and edge — is drawn where
            // the column and the gaps leave it at every frame of a ⌘S, the
            // page inside laid out once at its new size: a page given its
            // room before the column slides away reached past the window's
            // far edge with the card's own round corners, and the card's
            // edge was seen to grow out of the window and come back. Folded
            // away, the card is the whole window, edge to edge, its corners
            // square; it grows into that and back with the column's slide.
            stage
                .modifier(DevToolsStage(browser: browser))
                // A line along the page's top says the page is coming, as
                // Arc's (idea 269), clear of the card's round corners: with
                // the tabs folded away, where nothing else said it, and with
                // them in sight too, where it is in the line of sight and
                // says how far along the page is (#1650, idea 1281). Only
                // with its switch on (Settings › Appearance), off by default.
                .overlay(alignment: .top) {
                    if browser.prefs.showsLoadingLine, fullscreenTab == nil, let tab = browser.active {
                        TabLoadingLine(tab: tab)
                            .padding(.horizontal, cardCorner)
                    }
                }
                .padding(.leading, sideOnRight ? laidFar + panelRoom : 0)
                .padding(.trailing, sideOnRight ? 0 : laidFar + panelRoom)
                .padding(.bottom, laidFar)
                .padding(.leading, sideOnRight ? 0 : roomed.width)
                .padding(.trailing, sideOnRight ? roomed.width : 0)
                .padding(.top, roomed.height)
                // On whole pixels as it slides: between them, the page was
                // drawn resampled, soft, for the length of the slide.
                .modifier(PixelOffset(offset: CGSize(width: sideOnRight ? farGap - laidFar : chrome.width - roomed.width,
                                                     height: chrome.height - roomed.height),
                                      scale: displayScale))
                .modifier(CardEdge(on: cards && !browser.prefs.splitView && !browser.homeBehindChrome, insets: cardInsets,
                                   corner: cardCorner, scale: displayScale))
                // The page's own view cut to the card, on the same frames.
                .modifier(CardClip(card: cardInsets, corner: cardCorner, scale: displayScale,
                                   on: cards && !browser.homeBehindChrome, squareTop: rowsInCard))

            // An extension's side panel, on the side away from the column
            // (see SidePanel.swift); two pages in Split View share what's left.
            if panelRoom > 0 { sidePanel }

            // The column of tabs is Fold's, in its place beside the page or
            // folded away (see Fold.swift).

            if !browser.prefs.sidebar, !browser.folded, fullscreenTab == nil {
                TabBar(browser: browser)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            // The pointer reaching an auto-hidden sidebar's edge brings it
            // over the rows above the page.
            // The band a column hidden for good keeps free at its edge, for
            // the pointer to bring it out: the row above the page runs on
            // over it to the window's edge, as Arc's does.
            // Not `band`, the strip's own height, which the bookmarks bar
            // below still goes under: named so, it hid that one here, and
            // with the tabs across the top the bar was drawn over them (#2325).
            let hiddenEdge = browser.folded && browser.prefs.sideHides ? Fold.hiddenEdge : 0
            let side = chrome.width + hiddenEdge

            // The address above the page, with back, forward, reload and the
            // extensions (Toolbar.swift): beside the column's top row, inside
            // the page's card at its top, or across the page edge to edge.
            // Inside the card, the card's top above the page: its ground and
            // round corners, under the address and the bookmarks bar.
            if rowsInCard {
                // On the card's own edges: not past the band an auto-hidden
                // column's edge keeps free (`side`), which the rows leave.
                CardHead(scale: displayScale)
                    .frame(height: chrome.height - Metrics.cardGap)
                    .padding(.leading, sideOnRight ? farGap + rowsPanelRoom : chrome.width)
                    .padding(.trailing, sideOnRight ? chrome.width : farGap + rowsPanelRoom)
                    .padding(.top, Metrics.cardGap)
                    .transition(.opacity)
            }
            if toolbarShown {
                Toolbar(browser: browser, prefs: browser.prefs, ground: rowGround,
                        air: rowsInCard ? 8 : cards && !edgeToEdge ? 0 : 10)
                    // Beside the side panel rather than over it, with
                    // Settings' toolbar for the page beside it on.
                    .padding(.leading, sideOnRight ? farGap + rowsPanelRoom : side - hiddenEdge)
                    .padding(.trailing, sideOnRight ? side - hiddenEdge : farGap + rowsPanelRoom)
                    .padding(.top, rowsInCard ? Metrics.cardGap : 0)
                    .transition(.opacity)
                    // Over the bookmarks bar under it: the address's
                    // suggestions hang across the bar, and its folders drew
                    // over the first one and took its click (idea 1509).
                    .zIndex(1)
            }

            // The bookmarks bar, under the strip, the row above, or beside
            // the column's top — there on the window's ground above the
            // page's card, or in the card under the address, and no wider.
            if barShown {
                BookmarksBar(browser: browser, bookmarks: browser.bookmarks, ground: rowGround)
                    .padding(.leading, sideOnRight ? farGap + rowsPanelRoom : side)
                    .padding(.trailing, sideOnRight ? side : farGap + rowsPanelRoom)
                    .padding(.top, (rowsInCard ? Metrics.cardGap : band) + toolbarHeight)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .background { fullscreenWatch }
        .background { GeometryReader { geo in Color.clear.onAppear { windowRoom.update(geo.size) }
            .onChange(of: geo.size) { _, size in windowRoom.update(size) } } }
        .animation(uiMotion.glide, value: browser.prefs.sidebar)
        .animation(uiMotion.glide, value: browser.prefs.sidePosition)
        .onAppear {
            if room == nil { room = chrome }
            if farRoom == nil { farRoom = farGap }
            if paintedChrome == nil { paintedChrome = chrome }
        }
        .onChange(of: chrome) { old, new in
            if browser.prefs.liveReflow {
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { paintedChrome = new }
            } else {
                make(room: new, after: old)
            }
        }
        .onChange(of: browser.prefs.liveReflow) { _, live in
            roomTicket += 1
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                paintedChrome = chrome
                room = live ? nil : chrome
                farRoom = live ? nil : farGap
            }
        }
        // The column's edge let go where it was: the page its room at last.
        .onChange(of: edges.side == nil) { _, free in
            guard free, roomed != chrome else { return }
            roomTicket += 1
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                room = chrome
                farRoom = farGap
            }
        }
        // ⌘S folding the column: the page its room now, the column still
        // out over it, its far side past the window's edge; called off, the
        // column's room back. Never slid: what moves is the column, after.
        .onChange(of: browser.foldingAway) { _, away in
            roomTicket += 1
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                if away, sidebar {
                    // Edge to edge once folded: the whole window, at once.
                    room = CGSize(width: foldedWidth, height: cards && !barShown && !toolbarShown ? 0 : roomed.height)
                    farRoom = 0
                } else {
                    room = chrome
                    farRoom = farGap
                }
            }
        }
    }

    // With Split View off, the stage is the one it always was: a single
    // Page that is never rebuilt from one tab to the next (see Stage.swift).
    @ViewBuilder
    private var stage: some View {
        if browser.prefs.splitView {
            SplitStage(browser: browser, drag: browser.windows.tabDrag, aheadDrawn: browser.spaceMotion.aheadDrawn, corner: cardCorner, squareTop: rowsInCard, immersed: fullscreenTab?.id)
        } else if let tab = browser.active {
            Page(tab: tab, corner: cardCorner, squareTop: rowsInCard, browser: browser)
                .overlay {
                    if browser.prefs.showsLinks {
                        // Beside the downloads tab at the window's edge, not under it.
                        let room = browser.downloadsEdge ? DownloadFlight.edgeRoom : 0
                        LinkBubble(status: browser.linkStatus,
                                   leadingRoom: sideOnRight ? 0 : room, trailingRoom: sideOnRight ? room : 0)
                    }
                }
                // Developer Mode's bar, for a site in it (DevMode.swift).
                .overlay(alignment: .bottomTrailing) { DevBar(browser: browser, tab: tab) }
                .overlay(alignment: .topTrailing) {
                    if browser.finding, !browser.peekInFront {
                        FindBar(browser: browser)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let assistant = browser.assisting, assistant.tab == tab.id {
                        AssistantPanel(browser: browser, assistant: assistant)
                            .padding(.top, browser.finding ? 64 : 14)
                            .padding(.trailing, 14)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(uiMotion.settle, value: browser.assisting?.id)
                .overlay(alignment: .topLeading) {
                    if let asked = browser.suggestionShown, asked.tab == tab.id {
                        AccountList(browser: browser, asked: asked)
                            .transition(.opacity)
                    }
                }
                .animation(uiMotion.quick, value: browser.suggestionShown)
                .overlay(alignment: .topLeading) {
                    if let pairing = browser.applePairing, pairing.tab == tab.id {
                        ApplePairingCard(browser: browser, apple: browser.applePasswords, pairing: pairing)
                            .transition(.opacity)
                    }
                }
                .animation(uiMotion.quick, value: browser.applePairing)
        } else if browser.homeBehindChrome {
            Color.clear
        } else if browser.prefs.homeTheme != .off {
            HomeBackground(images: browser.prefs.homeImages, theme: browser.prefs.homeTheme, tuning: browser.prefs.homeTuning,
                           image: browser.prefs.homeThemeImage)
                .clipShape(Metrics.cardOutline(cardCorner, squareTop: rowsInCard))
        } else {
            Palette.ground
        }
    }

    /// What the column and the strip take from the page right now: animated
    /// as they come and go. With the page as a card, the column folded away
    /// still leaves the card's gap, and so does the top, unless the row above
    /// the page or the bookmarks bar is there: beside the card they take the
    /// gap's place, inside it (`rowsInCard`) they come after it.
    private var chrome: CGSize {
        let top = toolbarHeight + (barShown ? BookmarksBar.height : 0)
        if cards {
            // Folded away, edge to edge (see `edgeToEdge`).
            let gap = edgeToEdge ? 0 : Metrics.cardGap
            return CGSize(width: sidebar ? columnRoom : gap,
                          height: rowsInCard ? gap + top : top > 0 ? top : gap)
        }
        return CGSize(width: sidebar ? columnRoom : 0, height: band + top)
    }

    /// The column's width folded away: the room ⌘S gives the page before
    /// the column slides (see Browser.toggleFold).
    private var foldedWidth: CGFloat { 0 }

    /// The column folded away with the page as a card: the card takes the
    /// whole window, with no gap around it and square corners. Out over the
    /// page, the column is a card of its own (see Fold).
    /// Not for a column hidden until the pointer reaches the edge
    /// (Settings' Hide the column…): that is how it rests, and the page
    /// keeps its card, gap, edge and corners (idea 1522).
    private var edgeToEdge: Bool { cards && browser.folded && !browser.prefs.sideHides }

    /// The card's corners: square edge to edge.
    private var cardCorner: CGFloat { cards && !edgeToEdge ? Metrics.cardRadius : 0 }

    /// Where the card lies in the window, animated with the column: what
    /// the column and the strip take, and the gaps beyond.
    private var cardInsets: EdgeInsets {
        let far = farGap + panelRoom
        // The rows above the page inside the card: the card starts above them.
        return EdgeInsets(top: rowsInCard ? Metrics.cardGap : chrome.height, leading: sideOnRight ? far : chrome.width,
                          bottom: farGap, trailing: sideOnRight ? chrome.width : far)
    }

    /// The far gap the page is laid out to leave (see `farRoom`).
    private var laidFar: CGFloat { browser.prefs.liveReflow ? farGap : farRoom ?? farGap }

    /// The column's width: the setting, or where its edge is while held.
    private var sideWidth: CGFloat { edges.side ?? browser.prefs.laidColumnWidth }

    /// What the page leaves the column: its width, or with every space side
    /// by side (SpacesSpread.swift), the tray's and the panels', so the page
    /// shrinks to what is left beside them rather than lying under them.
    private var spreads: Bool { browser.spacesSpread && sidebar && browser.showsSpaces }
    private var needsWidth: Bool { panelUp || spreads }
    private var columnRoom: CGFloat {
        spreads ? SpacesSpread.width(browser.spaces.count, least: sideWidth, across: observedWidth,
                                     place: browser.spreadShows) : sideWidth
    }

    /// The page as a card on the window's ground: with the tabs down the
    /// side, the column out or folded away, the switch on, and neither the
    /// window nor a page filling the screen (see Browser.asCards).
    private var cards: Bool {
        browser.asCards && fullscreenTab == nil
    }

    /// The card's gap on the side away from the column, and along the bottom.
    private var farGap: CGFloat { cards && !edgeToEdge ? Metrics.cardGap : 0 }

    /// The side panel is up: an extension's page in it, the tab in front one
    /// that extension may see, and no page filling the screen.
    private var panelUp: Bool {
        browser.sidePanelShown && browser.sidePanel != nil && !browser.sidePanelHeld && fullscreenTab == nil
    }

    /// The side panel's width as drawn: as you left it, or narrower in a
    /// window too narrow to keep 320 points of page beside it.
    private var panelWidth: CGFloat {
        let asked = edges.panel ?? browser.prefs.sidePanelWidth
        let width = observedWidth > 0 ? observedWidth : windowRoom.size.width
        guard width > 0 else { return asked }
        let left = width - chrome.width - farGap * 2 - 320
        return max(240, min(asked, left))
    }

    /// What the side panel takes from the page: its width, and the card's
    /// gap before it with the page as a card, or its hairline edge to edge.
    /// Folded away, the panel goes edge to edge with the page.
    private var panelRoom: CGFloat {
        panelUp ? panelWidth + (panelCard ? Metrics.cardGap : 1) : 0
    }

    /// The side panel as a card: as the page is.
    private var panelCard: Bool { cards && !edgeToEdge }

    /// The rows above the page stop at the side panel, which rises beside
    /// them to the window's top (Preferences.panelToolbarBeside), as each
    /// page of a split has its own row (PaneToolbar).
    private var panelBeside: Bool {
        panelUp && browser.prefs.panelToolbarBeside && toolbarShown
    }

    /// What the rows above the page leave free at the panel's side.
    private var rowsPanelRoom: CGFloat { panelBeside ? panelRoom : 0 }

    /// The panel's top: under the rows above the page, or beside them where
    /// the page's card would start with no rows at all.
    private var panelTop: CGFloat {
        guard panelBeside else { return chrome.height }
        return cards ? (edgeToEdge ? 0 : Metrics.cardGap) : band
    }

    /// The panel's own toolbar (SidePanelToolbar), its foot on the line of
    /// the page's toolbar's beside it; nought without one.
    private var panelHead: CGFloat {
        guard panelBeside, browser.prefs.panelToolbar else { return 0 }
        return max(0, (rowsInCard ? Metrics.cardGap : 0) + toolbarHeight - panelTop)
    }

    private var sidePanel: some View {
        SidePanelBeside(browser: browser, prefs: browser.prefs, onLeft: sideOnRight,
                        card: panelCard, width: panelWidth, head: panelHead,
                        edges: edges)
            .padding(.top, panelTop)
            .padding(.bottom, farGap)
            .padding(sideOnRight ? .leading : .trailing, farGap)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: sideOnRight ? .topLeading : .topTrailing)
            .transition(.opacity)
    }

    /// The top bar is up when the tab and fold allow it, there are bookmarks,
    /// and the page isn't filling the screen.
    private var barShown: Bool {
        browser.bookmarksBarForTab && !browser.prefs.sideBookmarks && !browser.bookmarks.isEmpty
            && fullscreenTab == nil
    }

    /// The row above the page is up (Preferences.toolbar): not while a page
    /// fills the screen.
    private var toolbarShown: Bool {
        // A split with a toolbar on each page has no row above them all.
        browser.prefs.toolbar && fullscreenTab == nil && !browser.paneToolbarsShown
    }

    private var toolbarHeight: CGFloat {
        guard toolbarShown else { return 0 }
        return rowsInCard ? Toolbar.inCard(browser) : Toolbar.rowHeight(browser)
    }

    /// The address above the page, and the bookmarks bar under it, inside
    /// the page's card rather than on the window's ground above it (see
    /// Toolbar). Two pages side by side are each a card under the one row.
    private var rowsInCard: Bool {
        toolbarShown && cards && !edgeToEdge && !browser.homeBehindChrome
    }

    /// Beside a card, the window's ground; folded away (⌘S), the page is the
    /// whole window and the rows are on its ground, as in the card, never a
    /// grey band across the top of it.
    private var rowGround: RowGround {
        rowsInCard ? .card : cards && !edgeToEdge ? .frame : .own
    }

    /// The room the page is laid out to leave them. Off with live reflow
    /// (the default), it is set without animation and takes the new room
    /// once the slide is over (see `make(room:after:)`). With live reflow
    /// on, the page follows `chrome` on every frame of the slide, so its
    /// content reflows with the column. A column's edge held by the pointer
    /// and an icon-only turn are laid out once either way.
    private var roomed: CGSize {
        guard browser.prefs.liveReflow else { return room ?? chrome }
        if edges.side != nil, chrome.width > Metrics.cardGap {
            return CGSize(width: Metrics.sideMin, height: chrome.height)
        }
        if browser.columnTurning, let paintedChrome { return paintedChrome }
        return chrome
    }

    private var sideOnRight: Bool {
        browser.prefs.sidebar && browser.prefs.sidePosition == .right
    }

    /// Chrome going away gives the page its room at once, the page sliding
    /// out from under it at its new size. Chrome arriving slides over a page
    /// still at its old size, which gives up the room once the slide is over.
    /// A column being dragged wider or narrower is followed as it goes.
    private func make(room new: CGSize, after old: CGSize) {
        let now = roomed
        // The column's edge held: the page is laid out once, as wide as the
        // narrowest column would leave it, and from then on only slides
        // with the edge. Its far side always reaches past the card's, which
        // cuts it, so no strip of nothing opens there and nothing is laid
        // out again while the edge moves: resized every 40 points, the far
        // side jumped each time as the page caught up a frame late. Let go,
        // it is resized once, to its room (below).
        if edges.side != nil, new.height == now.height, new.width > Metrics.cardGap {
            roomTicket += 1
            let least = Metrics.sideMin
            guard now.width > least else { return }
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { room = CGSize(width: least, height: new.height) }
            return
        }
        // The card's far gap coming back as the column does (see
        // `edgeToEdge`): the page keeps the whole window until the slide is
        // over, the card closing in over it.
        let far = farGap
        let farComing = far > laidFar
        // Given already, with the chrome itself (see `immersing`).
        if now == new, !farComing {
            roomTicket += 1
            if farRoom != far {
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { farRoom = far }
            }
            return
        }
        // Out of nothing, or out of the card's gap (see chrome): never more
        // than that unless something is there. Edge to edge, the gap is
        // what arrives.
        let floor = Metrics.cardGap
        let arriving = (old.width <= floor && new.width > old.width, old.height <= floor && new.height > old.height)
        var at = now
        if !arriving.0 { at.width = new.width }
        if !arriving.1 { at.height = new.height }
        roomTicket += 1
        var still = Transaction()
        still.disablesAnimations = true
        // With Reduce Motion on, nothing slides: the page takes its new room
        // with the chrome, not after a slide that isn't there.
        withTransaction(still) {
            room = uiMotion.reduced ? new : at
            farRoom = uiMotion.reduced || !farComing ? far : laidFar
        }
        guard !uiMotion.reduced, arriving.0 || arriving.1 || farComing else { return }
        let ticket = roomTicket
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
            guard ticket == roomTicket else { return }
            withTransaction(still) {
                room = chrome
                farRoom = farGap
            }
        }
    }

    /// Everything that rises from the bottom edge to say one thing.
    private var bars: some View {
        VStack(spacing: 8) {
            announcement
            // A coding agent's question; never anything over the page once
            // it is answered (AgentBanner).
            AgentBar(browser: browser, agents: browser.automation.agents)
            // Wi-Fi that wants a sign-in; never in the way of the page.
            CaptivePortalBar(browser: browser, portal: browser.webPermissions.portal)
            if let ask = browser.asking {
                Group {
                    if ask.screen { ScreenQuestion(browser: browser, ask: ask) }
                    else { CaptureQuestion(browser: browser, ask: ask) }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let offer = browser.offering {
                PasswordOffer(browser: browser, offer: offer)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let offer = browser.cardOffering {
                CardSaveOffer(browser: browser, offer: offer)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            StoreOffer(browser: browser)
            if browser.veiling {
                hint("Click anything to hide it   ⌥-click all like it   ↑↓ wider, narrower   ⌘Z undo   esc done")
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 30)
        .animation(uiMotion.settle, value: browser.veiling)
        .animation(uiMotion.settle, value: browser.asking)
        .animation(uiMotion.settle, value: browser.offering)
        .animation(uiMotion.settle, value: browser.cardOffering)
    }

    /// Keep a window-centred address field clear of the column. It follows
    /// the edge continuously as the available room changes; in genuinely
    /// narrow windows it is fitted to the page beside the column (#2254).
    private func windowFieldInset(for width: CGFloat, scale: CGFloat = 1) -> CGFloat {
        guard sidebar else { return 0 }
        return Omnibox.columnInset(window: width, column: columnRoom, scale: scale)
    }

    /// The address field: raised over a page by ⌘L or ⌘K, and standing on its
    /// own whenever a tab has nowhere to be yet.
    @ViewBuilder
    private var field: some View {
        // SplitStage draws fields within their panes. Draw window-centred
        // fields here instead, with one owner for the keyboard.
        if (browser.fieldOnWindow && browser.spaceMotion.pageAhead == nil) || browser.fieldOverPeek {
            // Settings › The field in the middle of the window: over the
            // whole window, as Arc's, in place of the page's (idea 753).
            // And over a peek, whose panel covers the pane's field. It
            // keeps the place the setting gives it (see fieldOverPeek).
            ActiveWindowWidth(windowRoom: windowRoom) { width in
                let inset = windowFieldInset(for: width)
                Omnibox(browser: browser, over: true, high: browser.prefs.fieldOnWindow)
                    .padding(.leading, sideOnRight ? 0 : inset)
                    .padding(.trailing, sideOnRight ? inset : 0)
            }
        } else if browser.prefs.splitView, let tab = browser.windowBlankID {
            // Keep the blank page's tiles with its field and use the page's
            // vertical room, with the full window's width.
            let preview = tab != browser.activeID
            ActiveWindowWidth(windowRoom: windowRoom) { width in
                let scale = Omnibox.themedTuning(browser.prefs, high: false)?.fieldSize.scale ?? 1
                let inset = windowFieldInset(for: width, scale: scale)
                BlankField(browser: browser, tab: tab, preview: preview, host: .window)
                    .padding(.leading, sideOnRight ? 0 : inset)
                    .padding(.trailing, sideOnRight ? inset : 0)
            }
            .id(tab)
            .transaction { $0.animation = nil }
            .transition(.opacity)
            .padding(.top, chrome.height)
            .padding(.bottom, farGap)
        } else if !browser.prefs.splitView {
            let column = sidebar && browser.windowBlankID == nil ? columnRoom : 0
            ZStack {
                // Keep the arrow cursor across the New Tab canvas and site tiles
                // when leaving the address field in any direction (#2039).
                if browser.fieldShowing {
                    CursorGround()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea()
                }
                HomeGrid(browser: browser)
                // The iPhone beta, a line under the field for now (IPhoneAsk.swift).
                IPhoneAskNewTab(browser: browser)
                // Higher up on an empty tab for whoever asked (Settings ›
                // A new tab's field higher up); over a page it stays put.
                Omnibox(browser: browser, over: !(browser.active?.isBlank ?? true),
                        high: browser.prefs.newTabFieldHigh && (browser.active?.isBlank ?? true))
            }
            .padding(sideOnRight ? .trailing : .leading, column)
        }
    }

    /// What still comes over the page. Settings, History, Downloads,
    /// Bookmarks, Passwords, Bring Things Over and the release notes are
    /// tabs of their own now (see InternalPages.swift); what is left here
    /// either comes before there are tabs (Welcome) or comes once by itself
    /// and goes (What's New).
    @ViewBuilder
    private var panels: some View {
        if browser.welcoming {
            WelcomePanel(browser: browser, prefs: browser.prefs)
                .ignoresSafeArea()
        }
        // What's new, once after an update (see WhatsNew.swift). Every
        // version's notes are a tab.
        if browser.newsShowing, let release = WhatsNew.current {
            sheet {
                WhatsNewCard(release: release, close: { browser.newsShowing = false }, settings: {
                    browser.newsShowing = false
                    browser.show(InternalPage(.settings, SettingsPanel.Page.whatsNew.rawValue))
                }, open: { url in
                    browser.newsShowing = false
                    _ = browser.open(url, foreground: true)
                }, prefs: browser.prefs, enrollment: browser.windows.enrollment)
            } close: { browser.newsShowing = false }
        }
        // Help › Search for iPhone… (see IPhoneAsk.swift).
        if browser.iphoneAsking {
            sheet {
                IPhoneAskCard(enrollment: browser.windows.enrollment, close: { browser.iphoneAsking = false }, open: { url in
                    browser.iphoneAsking = false
                    _ = browser.open(url, foreground: true)
                })
            } close: { browser.iphoneAsking = false }
        }
        if browser.reviewing {
            // No dimming for this one: the whole point is to keep looking at
            // the page while the list offers to put things back on it.
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { browser.reviewing = false }
                HiddenPanelPlace(browser: browser)
                    .transition(.scale(scale: 0.97, anchor: .top).combined(with: .opacity))
            }
            .ignoresSafeArea()
            .transition(.opacity)
        }
        if let host = browser.styling {
            // The same: the page stays in view, wearing what you type.
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { browser.styling = nil }
                StylePanel(browser: browser, host: host)
                    .id(host)
                    .padding(.top, browser.prefs.stripHeight + 8)
                    .padding(.trailing, 14)
                    .transition(.scale(scale: 0.97, anchor: .topTrailing).combined(with: .opacity))
            }
            .ignoresSafeArea()
            .transition(.opacity)
        }
    }

    /// The ⌃Tab switcher, small windows' moons included. Its own property:
    /// written inline, body is more than the type checker will take.
    private var switcherOverlay: some View {
        TabSwitcherOverlay(
            switcher: browser.tabSwitcher, prefs: browser.prefs,
            tab: { [browser] id in browser.tabs.first { $0.id == id } ?? browser.windows.littleWindows.holding(id)?.tab },
            current: browser.activeID,
            glassy: browser.glassy,
            pick: { [browser] id in browser.commitTabSwitch(picking: id) }
        )
    }

    /// The window held, dressed and named for the page in front (see
    /// WindowTitle.swift), which it offers to your other devices too (see
    /// Handoff.swift).
    private var windowSetup: some View {
        ZStack {
            WindowSetup(mounts: mounts).onReceive(mounts, perform: setUp)
            WidthBridge(active: needsWidth, windowRoom: windowRoom, width: $observedWidth)
            if let tab = browser.active {
                // Not the window a view leaving it (Browsers.rehost)
                // was in: its name and its Handoff are the next browser's.
                let window = browser.window === window ? window : nil
                WindowTitle(tab: tab, window: window).id(tab.id)
                Handoff(tab: tab, prefs: browser.prefs, window: window).id(tab.id)
            }
        }
        // With no tab in front, nothing stays offered from the last one.
        .onChange(of: browser.activeID) { _, id in
            // Not from a window this view is leaving (Browsers.rehost).
            if id == nil, let window, browser.window === window { Handoff.offer(nil, in: window) }
        }
    }

    var body: some View {
        let _ = browser.draws.count("content")
        window_
            // The column folded away, and out again at the edge (see Fold.swift).
            .overlay(alignment: sideOnRight ? .trailing : .leading) {
                if fullscreenTab == nil {
                    Fold(browser: browser, prefs: browser.prefs, edges: edges)
                }
            }
            .overlay(alignment: .bottom) { bars }
            .overlay {
                // The peeks over the page, and their Mission Control over the
                // whole window: the layer knows where the page sits, so the
                // peeks can move out from it to the grid.
                PeekLayer(browser: browser,
                          pageInsets: EdgeInsets(top: chrome.height,
                                                 leading: sideOnRight ? 0 : chrome.width,
                                                 bottom: 0,
                                                 trailing: sideOnRight ? chrome.width : 0))
                    .ignoresSafeArea()
            }
            .overlay { SwipeSided(side: browser.spaceMotion.aheadDrawn) { _ in field } }
            // The card for a new space with the column as icons: too narrow
            // for its name and field, it comes over the page, beside the
            // column, as wide as it is anywhere else (idea 835).
            .overlay(alignment: sideOnRight ? .topTrailing : .topLeading) {
                if browser.makingSpace, sidebar, browser.prefs.iconColumn {
                    NewSpaceCard(browser: browser)
                        .frame(width: 260)
                        .background(Palette.ground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
                        .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
                        .padding(sideOnRight ? .trailing : .leading, sideWidth + 12)
                        .padding(.top, 60)
                        .transition(.opacity)
                }
            }
            // Every space's column side by side, from the button at the
            // column's foot (SpacesSpread.swift): over the column, in the
            // room the page gives up to them (columnRoom), the page beside.
            .overlay(alignment: sideOnRight ? .topTrailing : .topLeading) {
                if spreads {
                    // From the window's edge: the column is one of the panels
                    // while they are out, the tray in its place.
                    SpacesSpread(browser: browser, onRight: sideOnRight, least: sideWidth,
                                 page: PageCard(corner: cardCorner, top: cardInsets.top,
                                                bottom: cardInsets.bottom))
                        .frame(width: columnRoom, alignment: sideOnRight ? .trailing : .leading)
                        // Faded in and out: the panels themselves drop into
                        // place and fan out, and go back the same way
                        // (SpacesSpread.Phase).
                        .transition(.opacity)
                }
            }
            .overlay { panels }
            // A new download's file on its way to the downloads button.
            // Only with Settings › Appearance › Animate downloads on: off, nothing
            // here watches the downloads at all.
            .overlay {
                if browser.prefs.animatesDownloads || browser.downloadsEdge {
                    DownloadFlightLayer(browser: browser, gauge: browser.gauge, onRight: sideOnRight)
                }
            }
            .overlay { switcherOverlay }
            .overlay(alignment: .topTrailing) {
                if let job = browser.fileImport { ImportProgress(browser: browser, job: job) }
            }
            .environment(\.searchMotion, browser.prefs.motion)
            .environment(\.menuProbe, browser.windowTools.menuProbe)
            .environment(\.tabShortcutNumbers, browser.tabShortcutNumbers)
            .environment(\.swappedNumberKeys, browser.prefs.usesSpaces && browser.prefs.spacesOnCommand)
            // One gradient across the column, the bars and the ground alike.
            .environment(\.windowRoom, windowRoom)
            // And as strongly, Subtle, Rich, Vivid or Bold, as the space on screen asks.
            .environment(\.washStrength, browser.washStrength)
            // The live tab as a pane of Liquid Glass, where the Mac has it.
            .environment(\.liquidTabs, browser.prefs.liquidTabs && LiquidTab.available)
            .environment(\.pinCorner, browser.prefs.pinCorner.ratio)
            // The field comes on its spring, and goes quickly: once Return
            // is pressed the page is on its way, and the field is not what
            // there is to watch.
            .animation(browser.fieldShowing ? uiMotion.settle : uiMotion.quick, value: browser.fieldShowing)
            // Follow the native title bar in full screen. The page stays in
            // place when the menu bar overlays it or the buttons sit beside the tabs.
            .padding(.top, browser.revealPush)
            .ignoresSafeArea()
            .background(windowSetup)
            .onChange(of: browser.prefs.sidebar) { _, _ in
                DispatchQueue.main.async { Lights.refresh(window); measureLights() }
            }
            .onChange(of: browser.asCards) { _, _ in
                // The ground the page's card sits on, or the page's own.
                browser.paintGround(window)
            }
            .onChange(of: browser.glassy) { _, _ in browser.paintGround(window) }
            .onChange(of: browser.prefs.glassPages) { _, _ in browser.paintGround(window) }
            .onChange(of: browser.fullScreen) { _, _ in browser.paintGround(window) }
            // Square corners with the column folded away (see WindowCorners):
            // from the moment ⌘S gives the page the column's room.
            .onChange(of: browser.squareCorners) { _, square in
                browser.columnMotion.corners.set(window, square: square, animated: true, reduced: browser.prefs.motion.reduced)
            }
            // The lights sit on the strip's middle, which moves with its height.
            .onChange(of: browser.prefs.compactStrip) { _, _ in
                DispatchQueue.main.async { Lights.refresh(window); measureLights() }
            }
            .onChange(of: browser.prefs.sidePosition) { _, _ in
                DispatchQueue.main.async { Lights.refresh(window); measureLights() }
            }
            .onChange(of: browser.prefs.columnWidth) { _, _ in
                DispatchQueue.main.async { Lights.refresh(window); measureLights() }
            }
            // The stacked lights' band is a gap taller while the folded
            // column is a card, once as it starts and once as it docks.
            .onChange(of: browser.columnFloats) { _, _ in Lights.refresh(window) }
            // On the right, the lights sit in the column's corner, which
            // moves with its edge.
            .onChange(of: edges.side) { _, _ in
                guard sideOnRight else { return }
                DispatchQueue.main.async { Lights.refresh(window); measureLights() }
            }
            // Stepping away to another app: macOS draws its own resting
            // buttons, and on a light window they come out nearly white. Ours
            // go on in their place until the app comes back.
            .onReceive(held.lightsMoved) { measureLights() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                browser.tabSwitcher.cancel()
                if browser.commandHeld { browser.commandHeld = false }
                if browser.spaceKeysHeld { browser.spaceKeysHeld = false }
                measureLights()
                // Not in full screen, a split's half included: there macOS
                // brings its own buttons down with the title bar, and ours,
                // left where the window's buttons were before, made a second
                // row of them under it (idea 929).
                resting?.isHidden = window?.styleMask.contains(.fullScreen) ?? false
                // Only the window you were in, or every window's video would come.
                browser.appLeft()
                SecureInput.scheduleRelease()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if ours(note) != nil {
                    browser.windows.becameKey(browser)
                    browser.windowReturned()
                }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)) { _ in
                if browser.prefs.keepsWindow, browser.tabs.contains(where: \.immersed) { immersing() }
                browser.windowReturned()
                SecureInput.scheduleRelease()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { note in
                if let window, (note.object as? NSWindow) === window { browser.windowReturned() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMoveNotification)) { note in
                if ours(note) != nil { browser.windowMoved() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
                if ours(note) != nil { browser.windowVisibilityChanged() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
                if let window, (note.object as? NSWindow) === window {
                    browser.tabSwitcher.cancel()
                    if browser.commandHeld { browser.commandHeld = false }
                    if browser.spaceKeysHeld { browser.spaceKeysHeld = false }
                    SecureInput.scheduleRelease()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
                if let window = ours(note) { browser.fullScreen = true; FullScreenReveal.of(window, browser: browser).entering(); resting?.isHidden = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
                if let window = ours(note) {
                    browser.fullScreen = false
                    FullScreenReveal.of(window, browser: browser).leaving()
                    // The column's picture is full screen's alone (ColumnCarry).
                    browser.windows.slot(of: window).map(browser.windows.swipes.column.cancel(in:))
                }
            }
            // And as it is once there, or back: a way in that macOS gave up
            // on half way says so only by where the window ends up.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
                if let window = ours(note) {
                    browser.fullScreen = window.styleMask.contains(.fullScreen)
                    if browser.fullScreen { FullScreenReveal.of(window, browser: browser).entering() }
                    browser.paintGround(window)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
                if let window = ours(note) {
                    browser.fullScreen = window.styleMask.contains(.fullScreen)
                    browser.paintGround(window)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { note in
                if let window = ours(note) { browser.paintGround(window) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                if let window, browser.window === window { browser.paintGround(window) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                resting?.isHidden = true
                browser.appBack()
            }
            .onChange(of: browser.fieldShowing) { _, showing in
                if showing {
                    DispatchQueue.main.async { browser.askFocus() }
                } else {
                    handBack()
                }
            }
            .onChange(of: browser.activeID) { _, _ in handBack() }
            .animation(uiMotion.settle, value: browser.welcoming)
            .animation(uiMotion.settle, value: browser.newsShowing)
            .animation(uiMotion.settle, value: browser.iphoneAsking)
            .animation(uiMotion.settle, value: browser.reviewing)
            .animation(uiMotion.settle, value: browser.styling)
        .onAppear {
            browser.windows.commands.watch(browser, in: held)
            browser.askFocus()
            // Over a page, the page has the keys from the start. Left with
            // the window, the Mac's keyboard navigation handed them to the
            // first button that takes them, Reload, ringed.
            handBack()
            // Addresses from other apps have somewhere to go from here on.
            Links.hand(to: browser)
            browser.windows.bookmarkMenu.start(for: browser)
            browser.windows.watchFrames()
        }
    }

    /// Give the keyboard back to the page once the field is done with it.
    ///
    /// Nothing did this before, so after typing an address the window's first
    /// responder was a text field that no longer existed: typing went nowhere
    /// until you clicked the page. It also mattered more than it looked —
    /// WebAuthn refuses to run on a document that isn't focused, and so do a
    /// number of paste and shortcut handlers pages install for themselves.
    private func handBack() {
        guard !browser.fieldShowing, browser.editingTab == nil else { return }
        DispatchQueue.main.async {
            guard !browser.fieldShowing, browser.editingTab == nil else { return }
            // Search's own pages have no web view to hand the keys to, and
            // nor has a tab whose page is in another window
            // (Twins.takeLivePage): asking for one would build it empty.
            guard browser.active?.page == nil, let web = browser.active?.built, let window = web.window else { return }
            // Not in a window a trade gave the other browser (Browsers.rehost):
            // its keys are that one's. Any other, WebKit's full screen too, still.
            if browser.windows.tradedAway(window, from: browser) { return }
            if let responder = window.firstResponder as? NSView,
               responder === web || responder.isDescendant(of: web) { return }
            window.makeFirstResponder(web)
        }
    }

    // MARK: - the window

    /// A line at the bottom that comes into focus, says one thing, and goes.
    @ViewBuilder
    private var announcement: some View {
        if let text = browser.announcement {
            let symbol = browser.announcedSymbol
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink)
                        .accessibilityHidden(true)
                }
                Text(text)
                    .foregroundStyle(Palette.ink)
                    // A long file name gives way, not what follows it.
                    .lineLimit(symbol == nil ? nil : 1)
                    .truncationMode(.middle)
                // A file just saved: the line shows it in the Finder.
                if let file = browser.announcedFile, symbol != nil {
                    Quick("Open") { NSWorkspace.shared.open(file) }
                    Quick("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                } else if browser.announcedFile != nil {
                    Text("Show in Finder")
                        .foregroundStyle(Palette.muted)
                } else if browser.announcedTab != nil {
                    // A link opened behind: the line goes to it (#1897).
                    Text("Go to Tab")
                        .foregroundStyle(Palette.muted)
                }
            }
                .font(.system(size: 12))
                .contentShape(Capsule())
                .onTapGesture {
                    if let file = browser.announcedFile { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    else if browser.announcedTab != nil { browser.goToAnnouncedTab() }
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 9)
                .background(Palette.ground, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 18, y: 6)
                // Comes into focus where it stands, and goes out of it: no
                // travel, so it doesn't rise from or sink into the edge. With
                // Reduce Motion, a plain fade.
                .transition(uiMotion.reduced ? .opacity
                            : .modifier(active: Focus(blur: 8, scale: 0.9, opacity: 0),
                                        identity: Focus(blur: 0, scale: 1, opacity: 1)))
        }
    }

    /// A dark pill, for the one mode this browser has. It stays up for as long
    /// as the mode does, which is how you know you are still in it.
    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Palette.ground.opacity(0.92))
            .padding(.horizontal, 15)
            .padding(.vertical, 9)
            .background(Palette.ink.opacity(0.92), in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
    }

    /// The same dimmed ground and spring for every panel that floats over a
    /// page, so they read as one kind of thing.
    @ViewBuilder
    private func sheet<Panel: View>(
        @ViewBuilder _ panel: () -> Panel,
        close: @escaping () -> Void
    ) -> some View {
        ZStack {
            // The floor owns the cursor; see CursorGround.
            CursorGround()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
            Color.black.opacity(0.10)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
            panel()
                .transition(.scale(scale: 0.97).combined(with: .opacity))
        }
        .transition(.opacity)
    }

    /// True while the tabs are down the left, and not folded away (see Fold.swift).
    private var sidebar: Bool {
        browser.prefs.sidebar && !browser.folded && fullscreenTab == nil
    }

    /// The column has its own corner for the lights, so the page beside it
    /// starts at the very top; the strip needs a band.
    private var band: CGFloat {
        guard fullscreenTab == nil else { return 0 }
        // Folded, the strip is out of the window and the page has its height.
        return browser.prefs.sidebar || browser.folded ? 0 : browser.prefs.stripHeight
    }

    /// Either visible pane may give its page to WebKit's fullscreen window.
    /// Read through immersionRevision: a tab's going full screen and coming
    /// back are the tab's changes, not the browser's, and this view watches
    /// only the browser (see fullscreenWatch).
    private var fullscreenTab: Tab? {
        _ = immersionRevision
        guard browser.prefs.splitView else { return browser.active.flatMap { browser.fillsHere($0) ? $0 : nil } }
        if let split = browser.activeSplit,
           let immersed = browser.tabs.first(where: { split.contains($0.id) && browser.fillsHere($0) }) {
            return immersed
        }
        return browser.active.flatMap { browser.fillsHere($0) ? $0 : nil }
    }

    /// The pages on screen, watched for full screen. The page alone too: left
    /// unwatched, a video's full screen ended with nothing to draw the window
    /// again, and the column stayed away until something else did — until
    /// the column was switched off and on again, as it was reported.
    @ViewBuilder
    private var fullscreenWatch: some View {
        if browser.prefs.splitView, let split = browser.activeSplit {
            ForEach(browser.tabs.filter { split.contains($0.id) }) { pane in
                TabImmersionWatch(tab: pane) { immersing() }.id(pane.id)
            }
        } else if let active = browser.active {
            TabImmersionWatch(tab: active) { immersing() }.id(active.id)
        }
    }

    /// A page going full screen or coming back: everything around it at
    /// once, in one transaction and without animation — the column, the
    /// strip, the card's gap and corners, the bookmarks bar, the side panel,
    /// Split View's other page, and the room the page leaves them, given
    /// with them rather than after a slide (see `make(room:after:)`). WebKit's
    /// window covers ours both ways when this happens (see Tab.immersed), so
    /// there is nothing to watch move; one at a time, each in its own turn
    /// and on its own curve, they resized the page four or five times on the
    /// way back from a YouTube video.
    private func immersing() {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            // The folded column reads this too (Browser.fillsHere).
            browser.objectWillChange.send()
            immersionRevision += 1
            roomTicket += 1
            room = chrome
            farRoom = farGap
        }
    }

    /// Put the resting circles in the title bar, exactly over the buttons.
    private func measureLights() {
        guard let window,
              let close = window.standardWindowButton(.closeButton),
              let titlebar = close.superview
        else { return }

        // The circles of the window this view is in now: one moved here by
        // a trade (Browsers.rehost) finds those the other browser's view put
        // there, and its own are the other window's, which taken along
        // would leave that title bar without them.
        let view = titlebar.subviews.lazy.compactMap { $0 as? RestingLights }.first ?? RestingLights()
        if view.superview !== titlebar {
            view.frame = titlebar.bounds
            view.autoresizingMask = [.width, .height]
            titlebar.addSubview(view, positioned: .above, relativeTo: nil)
        }
        if resting !== view { resting = view }
        view.spots = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
            .map { $0.convert($0.bounds, to: view) }
        view.isHidden = NSApp.isActive || window.styleMask.contains(.fullScreen)
    }

    /// The window, once there is one: held, dressed, and named for the page
    /// in front so its name doesn't wait for the next change.
    private func setUp(_ window: NSWindow) {
        // A view in a window that is another browser's by now (a trade,
        // Browsers.rehost, moved it on again before this turn came) dresses
        // nothing there: dressed for it a tucked one, it went out of sight.
        // Asked of the window rather than of browser.window, which can still
        // be a closed window's when SwiftUI brings its own back anew.
        if browser.windows.tradedAway(window, from: browser) { return }
        held.window = window
        dress(window)
        if let tab = browser.active { WindowTitle.set(tab, in: window) }
        // Again for a view a trade moved here (Browsers.rehost): its onAppear
        // came in the window it left. Safe in any window: each is harmless twice.
        browser.windows.commands.watch(browser, in: held)
        browser.askFocus()
        handBack()
    }

    private func dress(_ window: NSWindow) {
        browser.window = window
        // Off screen at once, while a link's small window keeps the browser's
        // windows away (see Browsers.keepAway).
        browser.windows.putAway()
        // Tucked behind another profile's window before it had one: SwiftUI's
        // window, whose browser a relaunch tucks (Browsers.restore runs as
        // the scene appears, before this) when another profile was on screen
        // at quit. Nothing could order it out then, so it goes now, as a
        // tucked window opened by hand never comes in (#1060).
        if browser.tucked {
            window.animationBehavior = .none
            window.isExcludedFromWindowsMenu = true
            window.orderOut(nil)
        } else {
            // SwiftUI leaves the window of a Window scene out of the Window
            // menu, and so out of the Dock icon's list of windows and, it
            // seems, ⌘`'s round: with a second window open, there was no
            // going from one to the other there (idea 1047).
            window.isExcludedFromWindowsMenu = false
        }
        window.tabbingMode = .disallowed
        // The delegate that asks about Markdown drafts on closing; full
        // screen is macOS's own way in and out. Again on each setup: should
        // SwiftUI have put its own delegate back, that one goes behind anew.
        FullScreenTransition.adopt(window, in: browser.windows)
        window.receiveScriptCommands(for: browser)
        // No picture of the window for macOS's state restoration: Search
        // brings its windows back itself, from its own files. AppKit drew
        // one a while after launch and after each change, a buffer the
        // window's size in pixels (16 MB for a 1280-point window, 60 for a
        // 5K screen) that the allocator then kept as part of the app.
        window.disableSnapshotRestoration()
        // Light or dark is the app's to say (Settings › Appearance); the
        // window only has to be the ground colour that goes with it.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // A window put back in full screen is so before any notice says it.
        // Not a tucked one's: its browser keeps the layout of the window on
        // screen, which it comes into at once (OneWindow.fitTucked, rehost).
        if !browser.tucked { browser.fullScreen = window.styleMask.contains(.fullScreen) }
        let reveal = FullScreenReveal.of(window, browser: browser)
        if window.styleMask.contains(.fullScreen) { reveal.entering() }
        browser.paintGround(window)
        browser.columnMotion.corners.set(window, square: browser.squareCorners, animated: false, reduced: browser.prefs.motion.reduced)
        // The strip does the dragging, so the page underneath can't be grabbed
        // by accident while selecting text.
        window.isMovableByWindowBackground = false
        // Nor by its title bar, which the strip is all the way down: AppKit
        // would move the window on any drag there, a tab picked up to take
        // it elsewhere in the row included. DragStrip moves it instead. The
        // window stays movable, though — macOS's Window › Move & Resize, its
        // tiling and the tools that arrange windows ask for a movable one
        // (#286) — and is made unmovable only while the pointer is over the
        // strip (see DragStrip).
        window.isMovable = true

        // The traffic lights set in from the corner and centred in the strip's
        // height, in both modes, without a toolbar's rounder corners — see
        // Lights.swift. The column's first row is the strip's height too, so
        // its three doors sit on the lights' line.
        Lights.keep(window, position: WindowLightPosition(browser: browser, edges: edges), moved: held.lightsMoved)
        DispatchQueue.main.async { measureLights() }

        // The traffic lights are drawn — measured, they paint themselves — but
        // the window shows white where they are. The content view fills the
        // whole window, title bar included, and its layer was compositing over
        // the title bar's own. AppKit's subview order said otherwise; Core
        // Animation is the one actually deciding, so it is told directly.
        DispatchQueue.main.async {
            guard let close = window.standardWindowButton(.closeButton),
                  let container = close.superview?.superview,
                  let content = window.contentView,
                  let frame = content.superview
            else { return }
            // Full screen keeps the title bar in a window of its own (see
            // Lights.place); a window put back in full screen at launch, or
            // opened from one, has it there already. Taken back into this
            // window, its buttons showed at the window's foot, out of reach.
            // Full screen ending puts it back above the content view itself,
            // its zPosition kept.
            if container.superview === frame {
                frame.addSubview(container, positioned: .above, relativeTo: content)
            }
            container.wantsLayer = true
            container.layer?.zPosition = 10
        }
    }

    /// The window a notice is about, if it is this view's and still its
    /// browser's: a view whose browser traded windows (Browsers.rehost)
    /// can hear one more before it goes, about a window that now holds the
    /// other browser, which it would mark full screen or bring forward.
    private func ours(_ note: Notification) -> NSWindow? {
        guard let window, (note.object as? NSWindow) === window, browser.window === window else { return nil }
        return window
    }
}

/// A page's own fullscreen state changes without changing the Browser's tab
/// identity. Listen to both visible pages so the surrounding chrome follows.
private struct TabImmersionWatch: View {
    let tab: Tab
    let changed: () -> Void

    var body: some View {
        // Once the flag has changed (Tab.immersion), never before: what the
        // window works out from it at once must read the new value.
        Color.clear.frame(width: 0, height: 0)
            .onReceive(tab.immersion) { _ in changed() }
    }
}

/// The update command, as the updater stands: Check for Updates…, Install
/// Update when installing on its own is off, Download Update… when it
/// couldn't install itself, Restart to Update once a newer build is in place.
/// Its own view, so only the updater's changes redraw it (see SearchApp.body).
private struct UpdateMenuItem: View {
    @ObservedObject var updater: Updater

    var body: some View {
        switch updater.stage {
        case .none:
            Button(updater.checking ? "Checking for Updates…" : "Check for Updates…") { updater.checkByHand() }
                .disabled(updater.checking)
        case .waiting:
            Button("Install Update") { updater.install() }
        case .fetching:
            Button("Downloading Update…") {}
                .disabled(true)
        case .ready:
            Button("Restart to Update") { updater.relaunch() }
        case .offered:
            Button(updater.fetchingDisk ? "Downloading Update…" : "Download Update…") { updater.openDisk() }
                .disabled(updater.fetchingDisk)
        }
    }
}

/// SwiftUI's window, around whichever browser it holds now (see SceneSlot):
/// the slot's own AppKit view, whose browsers' views a trade moves in and
/// out (Browsers.rehost). No smaller than a browser can be laid out in.
struct SceneRoot: View {
    let slot: SceneSlot

    var body: some View {
        Slot(slot: slot)
            .ignoresSafeArea()
            .frame(minWidth: 640, minHeight: 420)
            .onAppear { slot.browser.windows.restoreOnce() }
    }

    /// A view of its own around the one slot: SwiftUI making its window
    /// again tears the old one's views down, and the slot itself, handed
    /// over, could be taken out of the new window by then.
    struct Slot: NSViewRepresentable {
        let slot: NSView

        func makeNSView(context: Context) -> NSView {
            // At the slot's own size, never zero: the browser's live view
            // inside would lay itself out at nothing before SwiftUI sizes it.
            let view = NSView(frame: NSRect(origin: .zero, size: slot.frame.size))
            slot.frame = view.bounds
            slot.autoresizingMask = [.width, .height]
            view.addSubview(slot)
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {}

        /// The room the window offers, taken as it is. Asked nothing,
        /// SwiftUI measured the slot by its fitting size: AppKit filled a
        /// layout engine with every view of the browser inside, at each
        /// step of a resize, and the window lagged as it zoomed or grew
        /// into full screen (#2255).
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
            guard let width = proposal.width, let height = proposal.height,
                  width.isFinite, height.isFinite else { return nil }
            return CGSize(width: width, height: height)
        }
    }
}

/// A file being brought in, in the background (#380): its name, how far it
/// has got, and Cancel — in the corner, in the quiet grey of everything
/// else that floats over the page.
private struct ImportProgress: View {
    @ObservedObject var browser: Browser
    let job: Browser.FileImportJob

    private var fraction: CGFloat? {
        guard let total = job.total, total > 0 else { return nil }
        return min(1, CGFloat(job.completed) / CGFloat(total))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(job.filename)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(job.message)
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
            bar
            footer
        }
        .padding(14)
        .frame(width: 250, alignment: .leading)
        .background(Palette.ground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 16, y: 5)
        .padding(20)
        .transition(.opacity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Importing \(job.filename), \(job.message)")
    }

    private var bar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.hairline)
                if let fraction {
                    Capsule().fill(Palette.ink.opacity(0.7)).frame(width: geo.size.width * fraction)
                }
            }
        }
        .frame(height: 3)
    }

    private var footer: some View {
        HStack {
            if let total = job.total, total > 0 {
                Text("\(job.completed.formatted()) of \(total.formatted())")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
            Button { browser.cancelFileImport() } label: {
                Text(job.cancelling ? "Cancelling…" : "Cancel")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(Palette.ink.opacity(0.07), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(job.cancelling)
        }
    }
}

/// Out of focus, smaller and clear, or none of those: the Saved line's way
/// in and out.
private struct Focus: ViewModifier {
    let blur: CGFloat
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content.blur(radius: blur).scaleEffect(scale).opacity(opacity)
    }
}

/// The History menu's last few places, drawn again when they change
/// (Browser.recentMenu) and not with every change to the window.
private struct RecentlyVisited: View {
    let browser: Browser
    @ObservedObject var menu: RecentMenu

    var body: some View {
        ForEach(browser.recentlyVisited) { trace in
            Button {
                browser.open(trace.url, foreground: true)
            } label: {
                MenuLine(title: trace.title.isEmpty ? Address.withoutWWW(trace.address) : trace.title, icon: browser.pageServices.display.icons.cached(for: trace.url))
            }
        }
    }
}

/// See Browser.recentMenu.
final class RecentMenu: ObservableObject {}
