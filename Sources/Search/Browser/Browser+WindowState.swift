import SwiftUI

extension Browser {
    /// ⇧⌘S. The same tabs, down the left or across the top.
    func toggleSidebar() {
        withAnimation(self.prefs.motion.glide) { prefs.sidebar.toggle() }
    }

    /// Asked for many times in each pass of the column (every row, the
    /// stage, the field): the last answer is kept until the row or the
    /// tab in front changes, rather than the row walked each time.
    var active: Tab? {
        if let activeHit, activeHit.id == activeID { return activeHit }
        let found: Tab?
        if let positions = cachedDirectory {
            found = activeID.flatMap(positions.position).map { tabs[$0] }
        } else {
            // A read during insertion need not build the switcher index.
            found = tabs.first { $0.id == activeID }
        }
        activeHit = found
        return found
    }

    /// How many things the window itself listens to: the same however many tabs have come and gone.
    var listeningCount: Int { bag.count }

    /// Its window is there to be seen — on screen, or behind a hidden app.
    /// Not one tucked behind another profile's.
    var isOpen: Bool { window != nil && !shut && !tucked }

    /// The room kept at the top for the window's buttons is let go: in full
    /// screen, unless Settings keeps the buttons beside the tabs there, drawn
    /// by Search itself (FullScreenLights, idea 1679).
    var lightsAway: Bool { fullScreen && !prefs.lightsInFullScreen }
    /// The window's buttons are Search's own, in the room macOS's leave.
    var ownLights: Bool { fullScreen && prefs.lightsInFullScreen }

    func toggleAlwaysOnTop() {
        alwaysOnTop.toggle()
    }

    func applyWindowLevel() {
        guard let window else { return }
        window.level = alwaysOnTop && !fullScreen ? .floating : .normal
    }

    /// Follow the native title bar when it is used and the menu bar is set
    /// to push the page down (#2112).
    var revealPush: CGFloat { ownLights || prefs.menuBarOverPage ? 0 : revealInset }

    var desktopMenuOverlap: CGFloat {
        guard !fullScreen, folded, !prefs.sidebar, let window else { return 0 }
        let screen = window.screen
        // Nothing kept for a menu bar at the top, on a screen that has one:
        // with one space across the displays, only the first does.
        let autoHidden = testAutoHiddenMenuBar ?? screen.map {
            abs($0.visibleFrame.maxY - $0.frame.maxY) < 0.5 && (NSScreen.screensHaveSeparateSpaces || $0 == NSScreen.screens.first)
        } ?? false
        guard autoHidden else { return 0 }
        let above = screen.map { max(0, $0.frame.maxY - window.frame.maxY) } ?? 0
        return Fold.menuOverlap(menuBar: max(NSApp.mainMenu?.menuBarHeight ?? 0, NSStatusBar.system.thickness),
                                above: above)
    }

    /// How far down the tabs hidden with ⌘S come out where the menu bar lies
    /// over the window (#2718): in full screen under what came down, or on
    /// the desktop when the pointer brought down an auto-hidden menu bar.
    var stripDrop: CGFloat {
        guard folded, !prefs.sidebar, revealPush == 0 else { return 0 }
        if !fullScreen { return desktopMenuDropped ? desktopMenuOverlap : 0 }
        guard ownLights else { return prefs.menuBarOverPage ? revealInset : 0 }
        guard let window, let screen = window.screen else { return 0 }
        return Fold.menuOverlap(menuBar: max(NSApp.mainMenu?.menuBarHeight ?? 0, NSStatusBar.system.thickness),
                                above: max(0, screen.frame.maxY - window.frame.maxY))
    }
    /// The page as a card on the window's ground, the one switch for it
    /// (see CardEdge): with the tabs down the side, unless Settings › Tabs ›
    /// The page as a card is off, and never with the window filling the
    /// screen, where the page goes edge to edge (#607). A page's own video
    /// filling the screen is the window's to add (see ContentView.cards).
    /// Settings › Appearance › Window › Keep the card in full screen, off
    /// unless turned on, keeps it there too, as Arc and Zen do (#1152).
    var asCards: Bool { prefs.sidebar && prefs.cards && (!fullScreen || prefs.cardsInFullScreen) }

    /// A window of your tabs: neither a popup nor the private window.
    var regularWindow: Bool { !isPopup && !privateWindow }
    /// Whether the window shows its spaces: never the private window's.
    var showsSpaces: Bool { prefs.usesSpaces && !privateWindow }
    /// The space's name over the column's rows (Settings › Spaces & Pins ›
    /// Advanced): never in the private window, which belongs to no space (#2533).
    var showsSpaceHeading: Bool { prefs.showsSpaceHeading && !privateWindow }
    var isPopup: Bool { websitePopup || extensionPopup != nil }
}
