import Combine
import SwiftUI
import WebKit

/// Back or Forward held: every page that way, nearest at the top, each with
/// its site's mark, as Safari and Chrome list them. Picking one goes straight
/// there, however many steps away. Read when the menu opens, so it is never
/// a page behind.
@MainActor
enum Rewind {
    static func menu(_ tab: Tab, back: Bool, in browser: Browser? = nil) -> NSMenu? {
        let pages = tab.pages(back: back)
        guard !pages.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for page in pages {
            let title = page.title.flatMap { $0.isEmpty ? nil : $0 } ?? page.url.host() ?? page.url.absoluteString
            let item = Pick(title: title, page: page, tab: tab, browser: browser)
            item.toolTip = page.url.absoluteString
            if let image = tab.services.display.icons.cached(for: page.url, shy: tab.shy, tab: tab)?.copy() as? NSImage {
                image.size = NSSize(width: 16, height: 16)
                item.image = image
            } else {
                item.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
            }
            // Each page's site, as the tabs show it.
            item.showImageAlways()
            menu.addItem(item)
        }
        return menu
    }

    /// The same list from a key or the address field, for the tab in front.
    static func show(_ browser: Browser, back: Bool) {
        guard let tab = browser.active else { return }
        show(tab, back: back, in: browser.window, browser: browser)
    }

    /// Under the tab's own Back or Forward button when it is on screen, as a
    /// hold opens it; otherwise from the page's top corner, since the button
    /// can be hidden (Settings › Appearance › Advanced › Buttons) or folded
    /// away with the column. Opened once the key or the field's Return is
    /// done with: popUp holds on until the menu closes.
    static func show(_ tab: Tab, back: Bool, in window: NSWindow?, browser: Browser? = nil) {
        tab.nav.historyButtons.pending = presentation(tab, back: back, in: window, browser: browser)
            .sink { $0.show() }
    }

    struct Presentation {
        let menu: NSMenu
        let view: NSView
        let point: NSPoint

        func show() { menu.popUp(positioning: nil, at: point, in: view) }
    }

    static func presentation(_ tab: Tab, back: Bool, in window: NSWindow?, browser: Browser? = nil)
        -> AnyPublisher<Presentation, Never> {
        Just(()).receive(on: DispatchQueue.main)
            .compactMap { [weak tab, weak window, weak browser] in
                guard let tab, let window, let menu = menu(tab, back: back, in: browser),
                      let (view, point) = anchor(tab, back: back, in: window) else { return nil }
                return Presentation(menu: menu, view: view, point: point)
            }
            .eraseToAnyPublisher()
    }

    static func anchor(_ tab: Tab, back: Bool, in window: NSWindow?) -> (NSView, NSPoint)? {
        let button = tab.nav.historyButtons.spots.allObjects.first { spot in
            guard spot.tab === tab, spot.back == back, spot.window === window, let content = window?.contentView,
                  !spot.isHiddenOrHasHiddenAncestor else { return false }
            return content.bounds.contains(spot.convert(spot.bounds, to: content))
        }
        if let button {
            return (button, NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 4 : -4))
        }
        // In the window, not the page: a menu opened in the page is taken
        // for its right-click menu and gets Translate Page added.
        guard let page = tab.built, page.window === window, let content = window?.contentView else { return nil }
        return (content, page.convert(NSPoint(x: 8, y: page.isFlipped ? 8 : page.bounds.maxY - 8), to: content))
    }

    /// A tab may briefly have both the previous button and the new
    /// window's one during a move. Neither should keep a view alive.
    final class Buttons {
        fileprivate let spots = NSHashTable<SpotView>.weakObjects()
        fileprivate var pending: AnyCancellable?
    }

    /// Behind a Back or Forward button: where it is, for `anchor`.
    struct Spot: NSViewRepresentable {
        let tab: Tab
        let back: Bool

        func makeNSView(context: Context) -> SpotView { SpotView() }

        func updateNSView(_ view: SpotView, context: Context) {
            if view.tab !== tab {
                view.tab?.nav.historyButtons.spots.remove(view)
                view.tab = tab
                tab.nav.historyButtons.spots.add(view)
            }
            view.back = back
        }
    }

    final class SpotView: NSView {
        weak var tab: Tab?
        var back = true
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private final class Pick: NSMenuItem {
        private weak var tab: Tab?
        private weak var browser: Browser?
        private let page: WKBackForwardListItem

        init(title: String, page: WKBackForwardListItem, tab: Tab, browser: Browser?) {
            self.page = page
            self.tab = tab
            self.browser = browser
            super.init(title: title, action: #selector(fire), keyEquivalent: "")
            target = self
        }

        required init(coder: NSCoder) { fatalError() }

        @MainActor @objc private func fire() {
            guard let tab else { return }
            let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
            if flags.contains(.command), let browser {
                _ = browser.openHistoryURL(page.url, from: tab, foreground: flags.contains(.shift))
            } else {
                tab.go(to: page)
            }
        }
    }
}
