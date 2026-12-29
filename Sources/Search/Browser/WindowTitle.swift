import AppKit
import Combine
import SwiftUI

// The window's name: never drawn, since the title bar is hidden, but read by
// macOS. A window without one is left out of the Dock icon's menu and the
// Window menu, so a window put away in the Dock could not be found again.
// It is named for the page in front, as Safari's are; a private tab only as
// one, since its page is nobody else's business.
struct WindowTitle: View {
    @ObservedObject var tab: Tab
    let window: NSWindow?

    /// What the window is called for a page: the name you gave the tab, else
    /// the page's own, else the app's.
    static func name(page: String, private shy: Bool) -> String {
        if shy { return "Private Tab" }
        let trimmed = page.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Search" : trimmed
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear(perform: apply)
            .onChange(of: tab.title) { _, _ in later() }
            .onChange(of: tab.name) { _, _ in later() }
    }

    private func apply() {
        if let window { WindowTitle.set(tab, in: window) }
    }

    /// A page's title changes in steps — gone as the next page commits,
    /// then its own, then often again as its scripts settle (YouTube's do on
    /// every video) — and each title the window took laid its title bar out
    /// again and put the traffic lights back: two or three times a link
    /// followed, on the main thread while the new page's frames waited for
    /// it (idea 1327). Only the last of a quick run is set, a moment on.
    private func later() {
        guard let window else { return }
        WindowTitle.soon(tab, in: window)
    }

    @MainActor
    private final class Waiting {
        weak var tab: Tab?
        var update: AnyCancellable?

        static var key: UnsafeMutableRawPointer {
            Unmanaged.passUnretained(Waiting.self as AnyObject).toOpaque()
        }
    }

    /// Long enough for a page's title to go and come back, short enough
    /// that the Window menu never shows the page before.
    static let settle: TimeInterval = 0.25

    @MainActor static func soon(_ tab: Tab, in window: NSWindow) {
        // Settle from the first change in a burst. Only its target changes.
        if let pending = objc_getAssociatedObject(window, Waiting.key) as? Waiting {
            pending.tab = tab
            return
        }
        let pending = Waiting()
        pending.tab = tab
        objc_setAssociatedObject(window, Waiting.key, pending, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        pending.update = Just(()).delay(for: .seconds(settle), scheduler: DispatchQueue.main)
            .sink { [weak window, weak pending] in
                guard let window, let pending else { return }
                if let tab = pending.tab { set(tab, in: window) }
                else { cancel(in: window) }
            }
    }

    private static func cancel(in window: NSWindow) {
        objc_setAssociatedObject(window, Waiting.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Names the window for the tab in front. Also called as the window is
    /// first set (WindowSetup), so its name doesn't wait for the next change.
    static func set(_ tab: Tab, in window: NSWindow) {
        // Even a matching title means the tab may have changed. An
        // old name must never replace the private title in the Dock.
        cancel(in: window)
        let title = name(page: tab.name ?? tab.title, private: tab.shy)
        guard window.title != title else { return }
        window.title = title
        // A new title makes AppKit lay the title bar out again, and the
        // traffic lights go back to where it puts them: the zoom button came
        // up out of line on each tab switch. Looked at now, and once more
        // after the layout that follows, and put back only if they moved.
        Lights.refreshIfMoved(window)
        DispatchQueue.main.async { [weak window] in
            if let window { Lights.refreshIfMoved(window) }
        }
    }
}
