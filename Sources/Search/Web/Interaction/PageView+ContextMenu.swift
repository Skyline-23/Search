import Combine
import WebKit

/// Only the requesting linkmenu operation owns this observation. If it
/// times out, a subsequent menu cannot execute the old request.
@MainActor
final class PageMenuProbe: NSObject {
    let choice: String
    fileprivate(set) var titles: [String] = []

    init(choice: String) { self.choice = choice }

    fileprivate func schedule(in menu: NSMenu) {
        perform(#selector(choose(_:)), with: menu, afterDelay: 0, inModes: [.eventTracking, .default])
    }

    @objc private func choose(_ menu: NSMenu) {
        if let index = menu.items.firstIndex(where: { $0.title == choice }) { menu.performActionForItem(at: index) }
        menu.cancelTracking()
    }
}

struct PageMenuState {
    weak var probe: PageMenuProbe?
    fileprivate var selection: String?
    fileprivate var selected: (text: String, at: Date)?
    fileprivate var webSearch: (target: AnyObject?, action: Selector?) = (nil, nil)

    /// WebKit's Inspect Element, handed on so the inspector's coat follows.
    fileprivate var inspectItem: (target: AnyObject?, action: Selector?) = (nil, nil)
    /// Where the menu was opened, for a developer tools package that
    /// inspects (DevToolsPackages.inspect).
    fileprivate var inspectPoint: NSPoint?
    fileprivate var inspection: AnyCancellable?

    /// WebKit's Open Link in New Window, handed on once the tab it makes is
    /// marked to stay behind. WebKit asks for that tab a moment later, from
    /// the page's process (Browser's createWebViewWith), so the mark lasts a
    /// second and is used up by the first tab asked for.
    fileprivate var openLink: (target: AnyObject?, action: Selector?) = (nil, nil)
    fileprivate var behindSince: Date?

    /// WebKit's Copy Link, for Copy Clean Link to clean what it copies.
    fileprivate var copyLink: (target: AnyObject?, action: Selector?) = (nil, nil)

    /// The picture under the right-click, told as WebKit's menu over it
    /// comes up (see ImageRelay): its address, or nil for none this app can
    /// act on, whether the menu stays WebKit's, and when.
    fileprivate var picture: (url: URL?, keep: Bool, at: Date)?

    /// Open Link in Split View: the same action, the tab it makes marked to
    /// go beside this page, for a second, as the one behind is.
    fileprivate var besideSince: Date?

    /// Open Link in Private Tab: the same action, the tab it would make
    /// marked, for a second, to be a private one instead (Browser's
    /// createWebViewWith opens it with nothing of this page's).
    fileprivate var privateSince: Date?
}

extension PageView {
    var picture: (url: URL?, keep: Bool, at: Date)? { menuState.picture }

    /// The page's own right-click menu. WebKit puts extensions' items for the
    /// page in it itself; Search adding them again showed each one twice.
    func preparePageMenu(_ menu: NSMenu, with event: NSEvent) {
        let link = menuLink
        menuLink = nil
        // Over a picture (ImageRelay, told just before this menu, for this
        // menu only): one that is no link gets this app's picture menu; one
        // that is keeps this one, its Copy Image and Download Image, which
        // on some sites do nothing, done by this app's own (PictureMenu).
        if let kept = menuState.picture, Date().timeIntervalSince(kept.at) < PictureMenu.fresh {
            menuState.picture = nil
            let replaced = PictureMenu.shape(menu, picture: kept.url, keep: kept.keep, board: surface.menus.clipboard.board, items: { [weak self] in
                self?.surfaceOwner?.pagePictureItems(for: $0) ?? []
            }, retarget: { [weak self] item in
                guard let self else { return }
                item.target = self
                item.action = item.identifier?.rawValue == "WKMenuItemIdentifierCopyImage" ? #selector(copyImage(_:)) : #selector(downloadImage(_:))
                item.representedObject = kept.url
            })
            if replaced { return }
        }
        menuState.picture = nil
        // WebKit's Open Link, first in the menu, does just what a click on
        // the link does, a new tab for a target=_blank link and a peek from
        // a pin included. In the top place it was what a hand used to
        // Chrome, Firefox or Arc chose for Open Link in New Tab, and the
        // page it was on went. None of those has it for a link.
        if let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierOpenLink" }) {
            menu.removeItem(at: index)
        }
        // WebKit names it for a window, but a new window's page arrives here
        // as a new tab (Browser's createWebViewWith), so it says so. The tab
        // stays behind this one, as in Safari and Chrome, and as a ⌘-click's
        // does; with ⌥ held the item becomes one that goes to it, WebKit's
        // own, as it always was. Without a mouse's middle button, this is
        // the way to a tab in the background that needs no key held.
        if let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow" }) {
            let item = menu.items[index]
            if let front = item.copy() as? NSMenuItem {
                front.title = "Open Link in New Tab and Go to It"
                front.keyEquivalentModifierMask = .option
                front.isAlternate = true
                menu.insertItem(front, at: index + 1)
            }
            // Keep the new-tab item and its Option alternate together.
            var at = index + 1
            while at < menu.items.count, menu.items[at].isAlternate { at += 1 }
            // With Split View on, the link beside this page instead, the two
            // as a pair. A copy of WebKit's item, for what WebKit reads off
            // it when the action reaches it.
            if surface.menus.prefs.splitView, let beside = item.copy() as? NSMenuItem {
                beside.title = "Open Link in Split View"
                beside.identifier = NSUserInterfaceItemIdentifier("SearchOpenLinkInSplitView")
                beside.keyEquivalentModifierMask = []
                beside.isAlternate = false
                beside.target = self
                beside.action = #selector(openLinkBeside(_:))
                menu.insertItem(beside, at: at)
                at += 1
            }
            // Open Link in Private Tab (#902), as the bookmarks bar has it:
            // after the items above, in a tab that keeps nothing. Not on a
            // private page, where Open Link in New Tab is private already.
            if configuration.websiteDataStore.isPersistent, let shy = item.copy() as? NSMenuItem {
                shy.title = "Open Link in Private Tab"
                shy.identifier = NSUserInterfaceItemIdentifier("SearchOpenLinkInPrivateTab")
                shy.keyEquivalentModifierMask = []
                shy.isAlternate = false
                shy.target = self
                shy.action = #selector(openLinkPrivate(_:))
                menu.insertItem(shy, at: at)
                at += 1
            }
            if let link, Date().timeIntervalSince(link.at) < 1,
               let browsers = OtherBrowsers(link.url, from: PopupGestureRelay.tab(for: self),
                                            enabled: surface.menus.prefs.offersOtherBrowsers) {
                menu.insertItem(browsers.linkItem, at: at)
            }
            menuState.openLink = (item.target, item.action)
            item.title = "Open Link in New Tab"
            item.keyEquivalentModifierMask = []
            item.target = self
            item.action = #selector(openLinkBehind(_:))
        }
        // Copy Clean Link (#594): under WebKit's Copy Link, the same link
        // without its tracking parameters. On the page itself, under Reload,
        // only when the page's own address has some, as Safari does.
        if let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierCopyLink" }) {
            let item = menu.items[index]
            if let clean = item.copy() as? NSMenuItem {
                menuState.copyLink = (item.target, item.action)
                clean.title = "Copy Clean Link"
                clean.identifier = NSUserInterfaceItemIdentifier("SearchCopyCleanLink")
                clean.target = self
                clean.action = #selector(copyCleanLink(_:))
                menu.insertItem(clean, at: index + 1)
            }
        } else if let url, CleanLink.clean(url) != url,
                  let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierReload" }) {
            let clean = NSMenuItem(title: "Copy Clean Link", action: #selector(copyCleanPage(_:)), keyEquivalent: "")
            clean.identifier = NSUserInterfaceItemIdentifier("SearchCopyCleanLink")
            clean.target = self
            clean.representedObject = url
            menu.insertItem(clean, at: index + 1)
        }
        // Bookmark This Page (Settings › Bookmarks from the right-click
        // menu): on the page itself, where Reload is, after Copy Clean Link
        // if that is there. Not over a link or a picture, whose menus are
        // theirs; a private page can be bookmarked from the Bookmarks menu
        // too, so it is here as well.
        if surface.menus.prefs.bookmarksFromMenu, surfaceOwner != nil,
           let reload = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierReload" }) {
            var at = reload + 1
            if at < menu.items.count, menu.items[at].identifier?.rawValue == "SearchCopyCleanLink" { at += 1 }
            let item = NSMenuItem(title: surfaceOwner?.pageIsBookmarked == true ? "Edit Bookmark\u{2026}" : "Bookmark This Page",
                                  action: #selector(bookmarkPage(_:)), keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("SearchBookmarkPage")
            item.target = self
            menu.insertItem(item, at: at)
        }
        // Disable Picture in Picture on This Site (Grounded): on the page
        // itself, under the items above, or last on a video, whose menu has
        // no Reload. Not over a link or a picture, whose menus are theirs.
        if let title = surfaceOwner?.pageGroundTitle {
            let names = menu.items.map { $0.identifier?.rawValue ?? "" }
            let item = NSMenuItem(title: title, action: #selector(groundSite(_:)), keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("SearchGroundSite")
            item.target = self
            if let last = names.lastIndex(where: {
                ["WKMenuItemIdentifierReload", "SearchCopyCleanLink", "SearchBookmarkPage"].contains($0)
            }), names.contains("WKMenuItemIdentifierReload") {
                menu.insertItem(item, at: last + 1)
            } else if names.contains("WKMenuItemIdentifierShowHideMediaControls") || names.contains("WKMenuItemIdentifierCopyMediaLink") {
                menu.addItem(.separator())
                menu.addItem(item)
            }
        }
        // Go to example.com (GoToSelection.swift): above Search with, or
        // after Copy Link on a link (#2532), when
        // the words selected where the right-click was are an address, or
        // have one in them. Told by the page just before this menu.
        if surface.menus.prefs.goToSelection, surfaceOwner != nil,
           let kept = menuState.selected, Date().timeIntervalSince(kept.at) < SelectedAddress.fresh,
           let target = SelectedAddress.url(in: kept.text),
           let at = SelectedAddress.place(in: menu.items.map { $0.identifier?.rawValue ?? "" }) {
            let item = NSMenuItem(title: SelectedAddress.title(for: target), action: #selector(goToSelection(_:)), keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("SearchGoToSelection")
            item.target = self
            item.representedObject = target
            menu.insertItem(item, at: at)
        }
        menuState.selected = nil
        // The bench's linkmenu: the item it names is chosen as the menu
        // comes up, the way a hand would choose it, and the menu goes.
        if Store.testing, let probe = menuState.probe {
            menuState.probe = nil
            probe.titles = menu.items.filter { !$0.isSeparatorItem }.map { item in
                item.submenu.map { sub in item.title + " › " + sub.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: " | ") } ?? item.title
            }
            probe.schedule(in: menu)
        }
        // Translate Page, off unless switched on in Settings (Translate.swift).
        if let item = translateItem() {
            menu.addItem(.separator())
            menu.addItem(item)
        }
        if let item = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierSearchWeb" }),
           let name = surfaceOwner?.pageSearchName {
            menuState.webSearch = (item.target, item.action)
            menuState.selection = nil
            evaluateJavaScript(PageView.selected, in: nil, in: .defaultClient) { [weak self] result in
                self?.menuState.selection = (try? result.get()) as? String ?? ""
            }
            item.title = "Search with \(name)"
            item.target = self
            item.action = #selector(searchSelection(_:))
        }
        // Inspect Element is WebKit's own, from this menu rather than the
        // View menu. Handed on, and then the coat, if one was asked for.
        if let item = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierInspectElement" }) {
            menuState.inspectItem = (item.target, item.action)
            menuState.inspectPoint = convert(event.locationInWindow, from: nil)
            item.target = self
            item.action = #selector(inspectFromPage(_:))
        }
    }

    /// Translate Page to <your language>, or Show Original once it is:
    /// nothing while the switch is off.
    func translateItem() -> NSMenuItem? {
        guard PageTranslator.enabled, let on = surfaceOwner?.pageIsTranslated else { return nil }
        let language = PageTranslator.targetName(surface.menus.prefs.translateTarget)
        let item = NSMenuItem(title: on ? "Show Original" : "Translate Page to \(language)", action: #selector(translatePage(_:)), keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func translatePage(_ item: NSMenuItem) { emit(.translate) }

    func keepSelection(_ text: String) { menuState.selected = (text, Date()) }
    @objc private func goToSelection(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { emit(.goTo(url)) }
    }
    @objc private func bookmarkPage(_ item: NSMenuItem) { emit(.bookmark) }
    @objc private func groundSite(_ item: NSMenuItem) { emit(.ground) }

    /// The words selected where the right-click was, read when the menu
    /// opens. The selection of a text field is its own, not the page's, so a
    /// field with the caret in it is asked first; a frame with the caret in it
    /// is looked into when it is of the same site. One of another site can't
    /// be, and gives nothing, so WebKit's own action takes the click, as it
    /// always did. A password field gives nothing either.
    static let selected = """
    (function read(doc) {
      var el = doc.activeElement;
      if (el && /^(IFRAME|FRAME)$/.test(el.tagName)) {
        try { return el.contentDocument ? read(el.contentDocument) : ''; } catch (e) { return ''; }
      }
      if (el && (el.tagName === 'TEXTAREA' || (el.tagName === 'INPUT' && el.type !== 'password'))) {
        try {
          var from = el.selectionStart, to = el.selectionEnd;
          if (typeof from === 'number' && typeof to === 'number' && to > from) return el.value.slice(from, to);
        } catch (e) {}
      }
      if (el && el.tagName === 'INPUT' && el.type === 'password') return '';
      var s = doc.getSelection();
      return s ? s.toString() : '';
    })(document)
    """

    @objc private func inspectFromPage(_ item: NSMenuItem) {
        if let point = menuState.inspectPoint, let browser, surface.menus.inspection.inspect(at: point, in: self, browser: browser) { return }
        let target = menuState.inspectItem.target, action = menuState.inspectItem.action
        menuState.inspection = surface.menus.inspection.inspectorReady(self).sink { [weak self] in
            guard let self, let action else { return }
            NSApp.sendAction(action, to: target, from: item)
            self.browser?.dressInspector(of: self)
        }
    }

    @objc private func openLinkBehind(_ item: NSMenuItem) {
        guard let action = menuState.openLink.action else { return }
        menuState.behindSince = Date()
        NSApp.sendAction(action, to: menuState.openLink.target, from: item)
    }

    /// Whether the tab being made now is the menu's, to stay behind.
    func takeBehind() -> Bool {
        defer { menuState.behindSince = nil }
        return menuState.behindSince.map { Date().timeIntervalSince($0) < 1 } ?? false
    }

    @objc private func copyCleanLink(_ item: NSMenuItem) {
        guard let action = menuState.copyLink.action else { return }
        let board = surface.menus.clipboard.board
        let count = board.changeCount
        NSApp.sendAction(action, to: menuState.copyLink.target, from: item)
        CleanLink.rewrite(board, since: count)
    }

    @objc private func copyCleanPage(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        CleanLink.copy(url, to: surface.menus.clipboard.board)
    }

    func keepPicture(_ url: URL?, keep: Bool) {
        menuState.picture = url == nil && !keep ? nil : (url, keep, Date())
    }

    @objc private func copyImage(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { emit(.image(url, copy: true)) }
    }

    @objc private func downloadImage(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { emit(.image(url, copy: false)) }
    }

    @objc private func openLinkBeside(_ item: NSMenuItem) {
        guard let action = menuState.openLink.action else { return }
        menuState.besideSince = Date()
        NSApp.sendAction(action, to: menuState.openLink.target, from: item)
    }

    /// Whether the tab being made now is the menu's, to go beside this page.
    func takeBeside() -> Bool {
        defer { menuState.besideSince = nil }
        return menuState.besideSince.map { Date().timeIntervalSince($0) < 1 } ?? false
    }

    @objc private func openLinkPrivate(_ item: NSMenuItem) {
        guard let action = menuState.openLink.action else { return }
        menuState.privateSince = Date()
        NSApp.sendAction(action, to: menuState.openLink.target, from: item)
    }

    /// Whether the tab being made now is the menu's, to be private.
    func takePrivate() -> Bool {
        defer { menuState.privateSince = nil }
        return menuState.privateSince.map { Date().timeIntervalSince($0) < 1 } ?? false
    }

    @objc private func searchSelection(_ item: NSMenuItem) {
        defer { menuState.selection = nil }
        guard let selection = menuState.selection, !selection.isEmpty else {
            if let action = menuState.webSearch.action { NSApp.sendAction(action, to: menuState.webSearch.target, from: item) }
            return
        }
        let words = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { emit(.search(words)) }
    }
}
