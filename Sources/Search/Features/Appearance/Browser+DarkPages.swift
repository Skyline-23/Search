import Combine
import Foundation

extension Browser {
    /// ⌘⇧R. The article, and nothing that was arranged around it.
    // MARK: - dark pages

    /// Whether ⇧⌘D has anything to do: on, not paused, and the frame dark,
    /// since a light frame darkens nothing.
    var canDusk: Bool { canDusk(active) }

    /// The same for a given tab: the site card's, which in Split View can be
    /// the page beside the one with the keys.
    func canDusk(_ tab: Tab?) -> Bool {
        prefs.darkensPages && !pageServices.display.appearance.paused && Dusk.frameIsDark
            && Dusk.host(of: tab?.pageAddress) != nil
    }

    /// ⇧⌘D: the site you're on, darkened or left as it is, the other way
    /// from now. Kept for the site; in a private tab, for this page alone.
    func toggleDusk() {
        if toLittle("view.dusk") { return }
        guard canDusk, let tab = active else { return }
        dusk(!tab.dusked, tab)
    }

    func dusk(_ on: Bool, _ tab: Tab) {
        guard let host = Dusk.host(of: tab.pageAddress) else { return }
        if tab.shy {
            tab.built?.evaluateInSearch(pageServices.display.appearance.forced(for: host, on, onGlass: tab.pageOnGlass))
        } else {
            pageServices.display.appearance.choose(on, for: host, native: tab.duskNative)
        }
    }

    /// ⌥⇧⌘D: every page as its site made it, until pressed again or Search
    /// quits. For showing someone a site the way they see it.
    func pauseDusk() {
        guard prefs.darkensPages else { return }
        pageServices.display.appearance.pause(!pageServices.display.appearance.paused)
        announce(pageServices.display.appearance.paused ? "Pages as their sites made them, until ⌥⇧⌘D" : "Light pages darkened again")
    }

    /// The darkening as it now stands, into every tab's next page and the
    /// page each is showing: taken over, let go, or, for a site not known
    /// yet, looked at.
    func redusk() {
        for tab in tabs + parkedTabs + shownApart {
            tab.arm(hiding: curtain.css(on: curtain.host(of: tab.address)))
            guard let web = tab.built else { continue }
            let host = Dusk.host(of: tab.pageAddress)
            if pageServices.display.appearance.unsure(host) {
                // ⇧⌘D taken back on a site dark by itself: the choice is
                // forgotten, so the site is "unsure" again, and duskLook
                // passes a darkened tab by. Let go here, or it stayed dark
                // (#2617).
                if Dusk.letsGoUnsure(dusked: tab.dusked, shy: tab.shy, native: tab.duskNative) {
                    web.evaluateInSearch(Dusk.letGo)
                } else {
                    duskLook(tab)
                }
            } else {
                web.evaluateInSearch(pageServices.display.appearance.update(for: host, onGlass: tab.pageOnGlass))
            }
        }
    }

    /// Pages this browser looks after that are no tab of its own: the peek,
    /// and small windows' (Little.swift). Left out, a site not known yet
    /// was never looked at in them, and stayed light (#2368).
    var shownApart: [Tab] {
        let littles = windows.littleWindows.all.map(\.tab).filter { $0.built?.navigationDelegate === self }
        return (allPeekPages + littles).filter { tab in !tabs.contains { $0 === tab } }
    }

    /// A page on a site not known to be light, looked at from outside as it
    /// is drawn (see Dusk.look). Light, and it is darkened now, and every
    /// page of the site after it from its first frame; dark, and it is left
    /// with nothing in it.
    /// The result arrives after any page script has run. A page that
    /// already has an answer needs no wait or subscription.
    @discardableResult
    func duskLook(_ tab: Tab) -> Future<Void, Never>? {
        let appearance = pageServices.display.appearance
        guard let web = tab.built, let url = web.url, let host = Dusk.host(of: url),
              appearance.unsure(host), !tab.dusked else { return nil }
        let look = Dusk.look(at: web).flatMap { [weak self, weak tab, weak web] dark -> AnyPublisher<Void, Never> in
            guard let self, let tab, let web, let dark, web.navigationDelegate === self,
                  tab.built === web, web.url == url, appearance.unsure(host) else {
                return Just(()).eraseToAnyPublisher()
            }
            tab.duskNative = dark
            if !tab.shy { appearance.saw(host, dark: dark) }
            guard !dark, let script = appearance.script(for: host, light: true, onGlass: tab.pageOnGlass) else {
                return Just(()).eraseToAnyPublisher()
            }
            let applied = web.evaluation(script)
            tab.arm(hiding: self.curtain.css(on: self.curtain.host(of: tab.address)))
            return applied.map { _ in () }.eraseToAnyPublisher()
        }
        // Finishing the fade must not cancel a slow measurement. Closing
        // the window, on the other hand, retires its outstanding requests.
        return pageReads.start(look, cancelled: ())
    }
}
