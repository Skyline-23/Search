import AppKit

/// A right-click on the column where there is no tab, pin or button of its
/// own to answer it — the space under the tabs, the gaps between groups,
/// the band at the top, the foot round its buttons — as Arc's sidebar
/// answers one: a new tab, a new folder, what is on the clipboard, and the
/// column's own settings. Right-clicks on a tab, a pin, a group or a
/// folder keep their own menus. With the tabs across the top, the empty
/// run after them answers with the same menu, less what only the column
/// has (#2293).
@MainActor
enum ColumnMenu {
    /// `strip`: the tabs across the top, where there are no pin folders and
    /// no column to hide.
    static func make(for browser: Browser, strip: Bool = false) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        @discardableResult
        func add(_ title: String, _ command: Command) -> NSMenuItem {
            let item = Item(title, command: command, in: browser)
            menu.addItem(item)
            return item
        }
        add("New Tab", .newTab)
        // As File › Reopen Closed Tab says it, a bulk close's count and the
        // key it has included: where there is no tab to right-click, this
        // is where a closed one is looked for (#2293).
        let reopen = add(browser.reopenTitle, .reopen)
        if let key = browser.windowTools.shortcuts.key(for: "file.reopen"), key.key.count == 1 {
            reopen.keyEquivalent = key.key
            var mask: NSEvent.ModifierFlags = []
            if key.command { mask.insert(.command) }
            if key.shift { mask.insert(.shift) }
            if key.option { mask.insert(.option) }
            if key.control { mask.insert(.control) }
            reopen.keyEquivalentModifierMask = mask
        }
        // Pins are a regular window's: the private window keeps none.
        if !strip, browser.prefs.showsPinFolders, browser.regularWindow, !browser.hidesPins {
            add("New Folder", .folder)
            add("New Live Folder…", .liveFolder)
        }
        if let url = pasted(for: browser) {
            menu.addItem(.separator())
            add("Paste and Go", .paste(url))
        }
        menu.addItem(.separator())
        // As View says it: a hidden column, out over the page because the
        // pointer brought it, is right-clicked only then, and ⌘S keeps it.
        if !strip { add(browser.foldTitle, .fold) }
        // Pins are a regular window's; this window's alone (Pinless.swift).
        if browser.regularWindow, browser.offersPinless { add(browser.pinlessTitle, .pinless) }
        // The space this column shows, into a bookmarks folder of its name
        // (SpaceFolders.swift), as its menu offers.
        if browser.prefs.usesSpaces, browser.regularWindow {
            let here = browser.space
            add("Convert “\(here.name)” to Folder…", .convert(here.id))
        }
        add(strip ? "Tab Settings…" : "Sidebar Settings…", .settings)
        return menu
    }

    /// An address on the clipboard, if that is what it holds: a link, or a
    /// name with a dot and no spaces. Words to search for are not offered.
    static func pasted(for browser: Browser) -> URL? {
        let value: String
        if let sample = browser.windowTools.menuProbe?.paste(for: browser) {
            value = sample
        } else {
            let board = browser.pageServices.clipboard.board
            value = board.string(forType: .string) ?? board.string(forType: .URL) ?? ""
        }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count < 4096, !text.contains(where: \.isWhitespace) else { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
           url.host?.isEmpty == false {
            return url
        }
        guard text.contains("."), !text.hasPrefix("."), !text.hasSuffix(".") else { return nil }
        guard let url = URL(string: "https://" + text), let host = url.host, host.contains(".") else { return nil }
        return url
    }

    private enum Command {
        case newTab, reopen, folder, liveFolder, paste(URL), fold, pinless, convert(UUID), settings
    }

    /// AppKit keeps the menu item, but a menu left open must not keep its
    /// window alive. The offered URL and space are the ones shown at open.
    private final class Item: NSMenuItem {
        private weak var browser: Browser?
        private let command: Command

        init(_ title: String, command: Command, in browser: Browser) {
            self.browser = browser
            self.command = command
            super.init(title: title, action: #selector(choose), keyEquivalent: "")
            target = self
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError() }

        @objc @MainActor private func choose() {
            guard let browser else { return }
            switch command {
            case .newTab: browser.launch()
            case .reopen: browser.reopen()
            case .folder: _ = browser.newPinFolder()
            case .liveFolder: LiveFolders.ask(for: browser, in: nil)
            case .paste(let url): browser.open(url, foreground: true)
            case .fold: browser.toggleFold()
            case .pinless: browser.togglePinless()
            case .convert(let space): browser.askFolderFromSpace(space)
            case .settings:
                browser.settingsPage = .tabs
                browser.tuning = true
            }
        }
    }
}
