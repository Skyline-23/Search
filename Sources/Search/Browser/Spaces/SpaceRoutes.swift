import Foundation
import URLRules

// Send links to a space (idea 255; #595, #721): links to chosen sites open
// in their space, with its sign-ins, as Arc's Air Traffic Control does.
// After @AdityaAmitK's #596 and #722, made smaller.
//
// Off unless turned on in Settings › Spaces & Pins, and only with spaces on.
// A rule is a site, its subdomains with it, and a space; the most specific
// site wins. It sends:
//
// - a link from another app (Search as the Mac's browser);
// - a link a page opens in a new tab — a target="_blank" click, ⌘-click,
//   the middle button, Open Link in New Tab — from a page in another space.
//
// The tab opens in that space, and the window that has it, or this one
// switched to it, comes to it. A link followed in its own tab, an address
// typed, a private tab's links, a window the page sizes ("Sign in with…",
// which needs its opener) and anything that isn't http or https stay where
// they are. So does a link whose rule names a space that has gone: the rule
// is passed over, and the link opens as it always did.
//
// Everything else, if chosen: a web link from another app that no rule
// names opens in that one space, the way Arc sends everything else to one.
// Only links from other apps: a page's new-tab links with no rule stay in
// its space, or every link a page opened would leave it. A small window or
// the panel asking which space, if on, still comes first for those.

typealias SpaceRoute = URLRules.SpaceRoute
typealias SpaceRoutes = URLRules.SpaceRoutes

extension SpaceRoutes {
    static let key = "spaces.links"
    static let rulesKey = "spaces.links.rules"
    static let otherKey = "spaces.links.other"

    // MARK: - windows

    /// The window that is to show `space`: one on screen already in it, the
    /// one in front first; otherwise `source`, or a window of the space's
    /// profile, switched to it. Nil if it couldn't be.
    @MainActor static func window(for space: Space, from source: Browser) -> Browser? {
        let windows = source.windows
        func showing(_ window: Browser) -> Bool {
            window.isOpen && window.regularWindow && window.spaceID == space.id
        }
        if let front = windows.front, showing(front) { return front }
        if let shown = windows.all.last(where: showing) { return shown }
        let window = space.profileID == source.profileID ? source : windows.open(profile: space.profileID)
        guard window.prefs.usesSpaces else { return nil }
        window.switchSpace(to: space.id)
        // With profiles in one window, the switch can bring that profile's
        // window into this one's place (see OneWindow.swift).
        return showing(window) ? window : windows.all.last(where: showing)
    }
}

extension Preferences {
    /// Menus, the chooser and Settings edit the same app's rules.
    func setSpaceRoute(_ site: String, to space: UUID) {
        var routes = spaceRoutes
        if let at = routes.firstIndex(where: { $0.site == site }) {
            routes[at].space = space
        } else {
            routes.append(SpaceRoute(site: site, space: space))
        }
        spaceRoutes = routes
    }

    func removeSpaceRoute(_ site: String) {
        spaceRoutes.removeAll { $0.site == site }
    }
}

@MainActor
struct SpaceRouter {
    let prefs: Preferences
    let directory: ProfileDirectory

    func pageLink(_ url: URL) -> Space? {
        SpaceRoutes.space(for: url, routes: prefs.spaceRoutes,
                          on: prefs.usesSpaces && prefs.sendsLinksToSpaces, spaces: directory.known)
    }

    func outsideLink(_ url: URL) -> Space? {
        SpaceRoutes.space(forOutside: url, routes: prefs.spaceRoutes, other: prefs.spaceForOtherLinks,
                          on: prefs.usesSpaces && prefs.sendsLinksToSpaces, spaces: directory.known)
    }
}

extension Browsers {
    var routes: SpaceRouter { SpaceRouter(prefs: preferences, directory: directory) }
}

extension Browser {
    /// For a link from another app: the window a rule, or the space for
    /// everything else, sends it to, already in its space. Nil to open it as
    /// always.
    func routed(_ url: URL) -> Browser? {
        guard !isPopup, let space = windows.routes.outsideLink(url), space.id != spaceID else { return nil }
        return SpaceRoutes.window(for: space, from: self)
    }

    /// A link a page opens in a new tab, opened in front in the space a rule
    /// sends it to. False when no rule sends it out of the page's space.
    func sendToSpace(_ url: URL, from source: Tab?) -> Bool {
        guard !isPopup, let source, !source.shy, let space = windows.routes.pageLink(url) else { return false }
        // A small window's page is in the space chosen for it, if one was.
        let here = parked.first { $0.value.tabs.contains { $0 === source } }?.key
            ?? windows.littleWindows.holding(source.id)?.chosenSpace ?? spaceID
        guard space.id != here, let target = SpaceRoutes.window(for: space, from: self) else { return false }
        target.open(url, foreground: true)
        if target !== self { windows.show(target) }
        return true
    }

    /// A link a small window's page opens in a new tab, opened in front as
    /// sendToSpace opens one: in the space a rule sends it to, else the
    /// space chosen for that window (see Links.open). False when none was
    /// chosen, or this window shows the chosen space and isn't tucked: the
    /// page has its sign-ins, and the tab opens here as always. Never here
    /// instead: a space gone is asked about again, as Open in Search asks
    /// (windows.littleWindows.keep); with spaces off, nothing opens.
    func sendToChosenSpace(_ url: URL, from source: Tab?) -> Bool {
        guard let source, let chosen = windows.littleWindows.holding(source.id)?.chosenSpace else { return false }
        // Tucked: the browser kept out of sight for another profile's small
        // window, maybe at the chosen space itself (see Browsers.outOfSight).
        guard chosen != spaceID || tucked else { return false }
        let space = windows.routes.pageLink(url)?.id ?? chosen
        guard let target = windows.window(showing: space) else {
            if directory.known[space] == nil { windows.linkChooser.ask(url, sender: nil) }
            return true
        }
        target.open(url, foreground: true)
        if target !== self { windows.show(target) }
        return true
    }
}
