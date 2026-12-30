import Foundation

/// A menu command, and the key it has unless you give it another.
struct Command: Identifiable, Sendable {
    enum Section: String, CaseIterable {
        case app = "Search", file = "File", edit = "Edit", view = "View", tabs = "Tabs", spaces = "Spaces", profiles = "Profiles", bookmarks = "Bookmarks", history = "History"
    }

    /// Settings › Shortcuts' search: by name, by key as the menus write it
    /// ("tab" and "⌘T" both find New Tab), or by the menu it sits in, so
    /// "bookmark" finds Add This Page too (#2134).
    func found(by hunt: String, key: KeyCombo?) -> Bool {
        let words = hunt.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return true }
        let display = key?.display ?? ""
        return title.localizedCaseInsensitiveContains(words)
            || section.rawValue.localizedCaseInsensitiveContains(words)
            || display.localizedCaseInsensitiveContains(words.replacingOccurrences(of: " ", with: ""))
    }

    let id: String
    let title: String
    let section: Section
    /// The key as the menus first had it, before ⌘1–⌘9 went to the spaces.
    let defaultKey: KeyCombo?
    let action: ShortcutAction

    init(_ id: String, _ title: String, _ section: Section, _ key: KeyCombo?, _ action: ShortcutAction) {
        self.id = id
        self.title = title
        self.section = section
        self.defaultKey = key
        self.action = action
    }

    @MainActor func run(_ browser: Browser) { action.run(browser) }

    static func named(_ id: String) -> Command? { byID[id] }
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// The same commands, keys and order as the menus (see App.swift).
    static let all: [Command] = [
        Command("app.settings", "Settings…", .app, KeyCombo(","), .settings),
        Command("app.welcome", "Welcome…", .app, nil, .welcome),
        Command("app.passwords", "Passwords…", .app, KeyCombo("l", option: true), .passwords),

        Command("file.newWindow", "New Window", .file, KeyCombo("n"), .newWindow),
        Command("file.newTab", "New Tab", .file, KeyCombo("t"), .newTab),
        Command("file.newPrivateTab", "New Private Tab", .file, KeyCombo("n", shift: true), .newPrivateTab),
        Command("file.reopen", "Reopen Closed Tab", .file, KeyCombo("t", shift: true), .reopen),
        Command("file.openAddress", "Open Address…", .file, KeyCombo("l"), .openAddress),
        Command("file.openFile", "Open File…", .file, KeyCombo("o"), .openFile),
        Command("file.closeTab", "Close Tab", .file, KeyCombo("w"), .closeTab),
        Command("file.closeWindow", "Close Window", .file, KeyCombo("w", shift: true), .closeWindow),
        Command("file.import", "Bring Things Over…", .file, nil, .importData),
        Command("file.exportSpaces", "Export Spaces…", .file, nil, .exportSpaces),
        Command("file.exportBookmarks", "Export Bookmarks…", .file, nil, .exportBookmarks),
        Command("file.exportHistory", "Export History…", .file, nil, .exportHistory),
        Command("file.share", "Share…", .file, nil, .share),
        Command("file.savePage", "Save Page As…", .file, nil, .savePage),
        Command("file.exportPDF", "Export as PDF…", .file, nil, .exportPDF),
        Command("file.print", "Print…", .file, KeyCombo("p"), .printPage),
        // A coding agent connected (AgentControl): Stop from the keyboard.
        Command("file.stopAgent", "Stop Agent", .file, KeyCombo(".", option: true, control: true), .stopAgent),

        Command("edit.pasteMatchStyle", "Paste and Match Style", .edit, KeyCombo("v", shift: true, option: true), .pasteMatchingStyle),
        Command("edit.find", "Find on Page…", .edit, KeyCombo("f"), .find),
        Command("edit.findNext", "Find Next", .edit, KeyCombo("g"), .findNext),
        Command("edit.findPrevious", "Find Previous", .edit, KeyCombo("g", shift: true), .findPrevious),
        Command("edit.copyCleanLink", "Copy Clean Link", .edit, KeyCombo("c", shift: true, option: true), .copyCleanLink),

        Command("view.sidebar", "Show Tabs in Sidebar", .view, KeyCombo("s", shift: true), .sidebar),
        Command("view.fold", "Hide Sidebar or Tab Bar", .view, KeyCombo("s"), .foldTabBar),
        // As Arc's View › Show Toolbar: the address row above the page, on or off.
        Command("view.toolbar", "Show Toolbar", .view, nil, .toolbar),
        // Settings › Appearance's Light or Dark, whichever isn't on screen (#2758).
        Command("view.look", "Toggle Dark Mode", .view, nil, .toggleAppearance),
        Command(Command.floatingSidebar, "Toggle Floating Sidebar", .view, nil, .floatingSidebar),
        // The puzzle button's list, as Arc's ⌘E. No key until you give one.
        Command(Command.extensions, "Extensions", .view, nil, .extensions),
        // Every tab group of the space at once, as Arc's folders (⌥⌘[ and ⌥⌘],
        // beside ⌘[ and ⌘], which go back and forward).
        Command("view.foldGroups", "Fold All Groups", .view, KeyCombo("[", option: true), .foldGroups),
        Command("view.unfoldGroups", "Unfold All Groups", .view, KeyCombo("]", option: true), .unfoldGroups),
        Command("view.reload", "Reload Page", .view, KeyCombo("r"), .reload),
        Command("view.reloadOrigin", "Reload Page From Origin", .view, KeyCombo("r", option: true), .reloadOrigin),
        Command(SiteDataReload.command, SiteDataReload.title, .view, nil, .clearSiteAndReload),
        Command("view.reader", "Reading Mode", .view, KeyCombo("r", shift: true), .reader),
        Command("view.float", "Float Video", .view, KeyCombo("p", shift: true), .floatVideo),
        // Native always-on-top window level (#1974). No default key so nothing
        // collides with existing shortcuts (⇧⌘T is Reopen Closed Tab); bindable
        // in Settings › Shortcuts.
        Command("view.alwaysOnTop", "Keep Window on Top", .view, nil, .alwaysOnTop),
        Command("view.sitePanel", "Show Side Panel", .view, nil, .sitePanel),
        Command("view.dusk", "Darken This Site", .view, KeyCombo("d", shift: true), .toggleDusk),
        Command("view.duskPause", "Pause Darkening", .view, KeyCombo("d", shift: true, option: true), .duskPause),
        Command("view.summarize", "Summarize Page", .view, nil, .summarize),
        Command("view.ask", "Ask About This Page…", .view, nil, .askAboutPage),
        // No key until you give one: Arc's ⇧⌘2 is a shifted digit, which
        // the menus read as a different character on many keyboards.
        Command("view.capture", "Capture…", .view, nil, .capture),
        Command("view.hide", "Hide Elements…", .view, KeyCombo("h", shift: true), .hideElements),
        Command("view.hidden", "Hidden on This Site…", .view, KeyCombo("u", shift: true), .hiddenElements),
        Command("view.style", "Edit Site Style…", .view, nil, .styleSite),
        Command("view.zoomIn", "Zoom In", .view, KeyCombo("+"), .zoomIn),
        Command("view.zoomOut", "Zoom Out", .view, KeyCombo("-"), .zoomOut),
        Command("view.actualSize", "Actual Size", .view, KeyCombo("0"), .resetZoom),
        Command("view.inspector", "Web Inspector", .view, KeyCombo("i", option: true), .inspector),
        Command("view.console", "JavaScript Console", .view, KeyCombo("j", option: true), .console),
        Command("view.inspect", "Inspect Element", .view, KeyCombo("c", option: true), .inspectElement),
        // Not ⌃D, Cra's: in a page's text field that deletes forward.
        Command("view.developerMode", "Developer Mode", .view, KeyCombo("i", shift: true, option: true), .developerMode),

        Command("tabs.back", "Back", .tabs, KeyCombo("["), .back),
        Command("tabs.forward", "Forward", .tabs, KeyCombo("]"), .forward),
        // No key until you give one (#2369): the list a held Back or Forward
        // shows, for whoever works from the keyboard or hides those buttons.
        Command("tabs.backHistory", "Show Back History", .tabs, nil, .backHistory),
        Command("tabs.forwardHistory", "Show Forward History", .tabs, nil, .forwardHistory),
        Command("tabs.next", "Next Tab", .tabs, KeyCombo("]", shift: true), .nextTab),
        // ⌃Tab's switcher, most recently used first, on a key of your own
        // (Arc lets you move it). Held, its ⌃, ⌥ or ⌘ keeps the switcher up;
        // with ⇧ too it walks back. No menu line: the key is read before the
        // menus (see WindowKeys.take and ShortcutStore.recentSwitch).
        Command(Command.recentTabs, "Switch to Recent Tab", .tabs, KeyCombo("tab", command: false, control: true), .recentTabs),
        Command("tabs.previous", "Previous Tab", .tabs, KeyCombo("[", shift: true), .previousTab),
        // A jump list of the tabs you were on, one press a step: no key of
        // their own, so nothing changes for anyone who doesn't set one
        // (⌃- and ⌃= are free).
        Command("tabs.visitedBack", "Previous Visited Tab", .tabs, nil, .visitedBack),
        Command("tabs.visitedForward", "Next Visited Tab", .tabs, nil, .visitedForward),
        Command("tabs.search", "Search Tabs…", .tabs, KeyCombo("k"), .searchTabs),
        // ⌥⌘N, Chrome's on the Mac: ⌃⌘S is the Mac's own Show Sidebar, and
        // sits beside ⌘S, which folds the tabs away.
        Command("tabs.split", "Split Current Page", .tabs, KeyCombo("n", option: true), .splitView),
        // No key until you give one (#2182): one more empty page beside the
        // one with the keys, up to four, and on a page alone a split as
        // ⌥⌘N makes one. Given ⌥⌘N, a split grows to four rather than
        // coming apart.
        Command("tabs.addPane", "Add Page to Split View", .tabs, nil, .addPane),
        Command("tabs.focusLeftPane", "Focus Left Page", .tabs, KeyCombo("left", control: true), .focusLeftPane),
        Command("tabs.focusRightPane", "Focus Right Page", .tabs, KeyCombo("right", control: true), .focusRightPane),
        Command("tabs.focusOtherPane", "Focus Other Page", .tabs, nil, .focusOtherPane),
        Command("tabs.swapSplit", "Swap Pages", .tabs, nil, .swapSplit),
        Command("tabs.separateSplit", "Separate Split Tabs", .tabs, nil, .separateSplit),
        // No key until you give one: either unpins a pinned tab, as ⌥⌘N
        // takes away the split it made. With the rows off every pin is a
        // square, and so is the row's.
        Command("tabs.pin", "Pin Tab", .tabs, nil, .pinTab),
        Command("tabs.pinRow", "Pin Tab as Row", .tabs, nil, .pinRow),
        // No key until you give one (#2832), as Pin Tab: the row's Back to
        // Pinned Page, for the pin on screen, square or row.
        Command("tabs.pinHome", "Back to Pinned Page", .tabs, nil, .pinHome),
        Command("tabs.rename", "Rename Tab", .tabs, nil, .renameTab),
        Command("tabs.duplicate", "Duplicate Tab", .tabs, KeyCombo("d"), .duplicate),
        Command("tabs.copyAddress", "Copy Address", .tabs, KeyCombo("c", shift: true), .copyAddress),
        Command("tabs.copyMarkdown", "Copy as Markdown Link", .tabs, nil, .copyMarkdown),
        Command("tabs.pasteAndGo", "Paste and Go", .tabs, KeyCombo("v", shift: true), .pasteAndGo),
        Command("tabs.closeOthers", "Close Other Tabs", .tabs, nil, .closeOthers),
        // No key until you give one: the right-click menu's, for the tab in
        // front, so a key can be given in Settings › Shortcuts.
        Command("tabs.closeBelow", "Close Tabs Below", .tabs, nil, .closeBelow),
        Command("tabs.closeAbove", "Close Tabs Above", .tabs, nil, .closeAbove),
        // No key until you give one, as Pin Tab (#1790).
        Command("tabs.sleep", "Put Tab to Sleep", .tabs, nil, .sleepTab),
        Command("tabs.mute", "Stop Sound in Tab", .tabs, KeyCombo("m", shift: true), .mute),

        Command("bookmarks.add", "Add This Page", .bookmarks, KeyCombo("b", shift: true), .addBookmark),
        Command("bookmarks.show", "Show Bookmarks…", .bookmarks, nil, .showBookmarks),
        Command("bookmarks.bar", "Show Bookmarks Bar", .bookmarks, nil, .bookmarksBar),

        Command("history.show", "Show History…", .history, KeyCombo("y"), .showHistory),
        Command("history.downloads", "Downloads…", .history, KeyCombo("j", shift: true), .downloads),
        Command(Command.downloadsPanel, "Toggle Downloads Side Panel", .history, nil, .downloadsPanel),
        Command("history.archive", "Archived Tabs…", .history, nil, .archive),
        Command("history.clearData", "Clear Browsing Data…", .history, KeyCombo("delete", shift: true), .clearData),
        Command("history.clear", "Clear History…", .history, nil, .clearData),
    ] + (1...9).map { number in
        Command("spaces.\(number)", "Space \(number)", .spaces,
                KeyCombo(String(number), command: false, control: true), .space(number))
    } + [
        // As the swipe goes, and stopping at the ends as it does. No key
        // until you give one in Settings › Shortcuts (idea 761).
        Command("spaces.next", "Next Space", .spaces, nil, .nextSpace),
        Command("spaces.previous", "Previous Space", .spaces, nil, .previousSpace),
        // No key until you give one, and listed only once there are two
        // profiles (#1437). Next and Previous go round, so one key goes
        // back and forth between two profiles.
        Command("profiles.next", "Next Profile", .profiles, nil, .nextProfile),
        Command("profiles.previous", "Previous Profile", .profiles, nil, .previousProfile),
    ] + (1...9).map { number in
        Command("profiles.\(number)", "Profile \(number)", .profiles, nil, .profile(number))
    }
}

extension Command {
    /// The recent-tabs switcher's id (⌃Tab unless changed).
    static let recentTabs = "tabs.recent"
    static let downloadsPanel = "history.toggleDownloadsPanel"
    static let floatingSidebar = "view.floatingSidebar"
    static let extensions = "view.extensions"

    /// Split View's commands: with it off, not listed, and their keys go on
    /// to the page.
    static let split: Set<String> = ["tabs.split", "tabs.addPane", "tabs.focusLeftPane", "tabs.focusRightPane", "tabs.focusOtherPane",
                                     "tabs.swapSplit", "tabs.separateSplit"]
    /// The AI add-on's: with it off, not listed.
    static let ai: Set<String> = ["view.summarize", "view.ask"]
    /// Dark pages': with them off, not listed, and their keys go on to the page.
    static let dusk: Set<String> = ["view.dusk", "view.duskPause"]
    /// The archive's: with tabs never closing by themselves, not listed.
    static let archive: Set<String> = ["history.archive"]
    /// Capture…: with Capture pages off, not listed, and its key goes on to the page.
    static let capture: Set<String> = ["view.capture"]
    /// Edit Site Style…: with Your own style for a site off, not listed,
    /// and its key goes on to the page.
    static let styles: Set<String> = ["view.style"]
}
