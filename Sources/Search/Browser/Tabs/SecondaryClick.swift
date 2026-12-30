import AppKit

/// AppKit can keep a hit-test view after SwiftUI replaces its row. The
/// view owns no browser or tab, and asks for the current menu at the
/// instant of the click, not when the row was drawn.
@MainActor
struct SecondaryClick {
    enum Action {
        case column
        case strip
        case spaces
        case history(back: Bool)
        case bookmarks
        case extensions
    }

    private let action: Action
    private weak var browser: Browser?
    private weak var tab: Tab?

    init(_ action: Action, in browser: Browser, tab: Tab? = nil) {
        self.action = action
        self.browser = browser
        self.tab = tab
    }

    var opensTab: Bool {
        switch action {
        case .bookmarks, .extensions: true
        case .column, .strip, .spaces, .history: false
        }
    }

    func menu() -> NSMenu? {
        guard let browser else { return nil }
        switch action {
        case .column: return ColumnMenu.make(for: browser)
        case .strip: return ColumnMenu.make(for: browser, strip: true)
        case .spaces: return SpaceMenu.menu(for: browser, at: NSEvent.mouseLocation)
        case .history(let back):
            guard let tab else { return nil }
            return Rewind.menu(tab, back: back, in: browser)
        case .bookmarks, .extensions: return nil
        }
    }

    func openTab() {
        guard let browser else { return }
        switch action {
        case .bookmarks: browser.openBookmarksTab()
        case .extensions:
            if #available(macOS 15.4, *) { browser.extensionOwner.openManager(in: browser) }
        case .column, .strip, .spaces, .history: break
        }
    }
}
