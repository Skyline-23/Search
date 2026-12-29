import AppKit
import Combine

extension NSWindow {
    /// A strip and the page below it can both claim the same title bar.
    /// Keep their bookkeeping on that native window, including a little
    /// window whose page can move between hosts.
    @MainActor var titleBarDrag: TitleBarDrag {
        let key = Unmanaged.passUnretained(TitleBarDrag.self as AnyObject).toOpaque()
        if let state = objc_getAssociatedObject(self, key) as? TitleBarDrag { return state }
        let state = TitleBarDrag(window: self)
        objc_setAssociatedObject(self, key, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }
}

@MainActor
final class TitleBarDrag {
    private weak var window: NSWindow?
    private weak var page: NSView?
    private var hovered = 0
    private var pageHeld = false
    private var zone = Zone()
    private let targets = OneShotSubscriptions()

    fileprivate init(window: NSWindow) {
        self.window = window
    }

    /// Movable unless a strip or the page below it has a control here.
    var movable: Bool { hovered == 0 && !pageHeld }

    /// The corner strip can overlap the tab row.
    func holdStrip(_ on: Bool) {
        hovered = max(0, hovered + (on ? 1 : -1))
        window?.isMovable = movable
    }

    private func setHeld(_ on: Bool) {
        guard on != pageHeld else { return }
        pageHeld = on
        window?.isMovable = movable
    }

    /// The page in a window's title bar: where the pointer is there (nil
    /// once it has left), whether a question to the page is out and for
    /// where, and the page's last answer, in the window's coordinates,
    /// and where it was asked for.
    private struct Zone {
        var at: NSPoint?
        var asking = false
        var box: NSRect?
        var answered: NSPoint?

        /// Held where the last answer says the page has something, and
        /// wherever the page has not answered yet: Amazon's page, busy,
        /// took longer than a moving pointer to answer (bench, hidden,
        /// over 0.4 s), and a press in that time is the page's rather
        /// than the window's. Let go only where the page said it has
        /// nothing.
        func holds(_ point: NSPoint) -> Bool {
            box?.contains(point) == true || answered != point
        }
    }

    /// The page in the title bar. With the tabs in the column the page
    /// goes up to the window's top, and AppKit takes the top 32 points of
    /// a window with a see-through title bar as title bar: a single press
    /// anywhere there, on whatever view, starts the window's drag, before
    /// the view under it hears of the press, while the window is movable
    /// (NSWindow _shouldStartWindowDragForEvent:: movable, see-through,
    /// not full screen, in the title bar's frame). Amazon's search box
    /// starts 11 points down its page, under the band (Fold.top, 12
    /// points), and most of it lay in those 32: a press-drag to select its
    /// text moved the window though the band handed its own part to the
    /// page (idea 935). So, as for a tab in the row (#668), the window is
    /// unmovable while the pointer is over what the page has to press
    /// there, asked of the page as the band asks it (PageUnder), at each
    /// move the page hears (PointerGate), and until the page has
    /// answered (Zone.holds). The last answer holds the window at once
    /// while the pointer stays over the same thing; over empty page,
    /// once the page has said so, the window is movable, for window
    /// managers (idea 744), as over the band.
    func holdForPage(_ page: NSView, at point: NSPoint) {
        guard let window, page.window === window else { return }
        var inside = false
        if point.y >= window.contentLayoutRect.maxY, !window.styleMask.contains(.fullScreen),
           let frame = window.contentView?.superview,
           let hit = frame.hitTest(frame.convert(point, from: nil)) {
            inside = hit === page || hit.isDescendant(of: page)
        }
        guard inside else { return releaseForPage(page) }
        if self.page !== page {
            targets.cancelAll()
            self.page = page
            zone = Zone()
        }
        zone.at = point
        setHeld(zone.holds(point))
        askZone()
    }

    /// One question at a time. When the pointer moves during a WebKit
    /// request, follow up with just its last position.
    private func askZone() {
        guard let window, let page, !zone.asking, let at = zone.at else { return }
        zone.asking = true
        targets.observe(PageUnder.target(in: window, at: at)) { target in
            target.sink { [weak self, weak page] hit in
                guard let self, let page, self.page === page else { return }
                self.zone.asking = false
                self.zone.box = hit?.rect
                self.zone.answered = at
                guard let now = self.zone.at else { return }
                self.setHeld(self.zone.holds(now))
                if now != at { self.askZone() }
            }
        }
    }

    /// A late exit from another page cannot release this page's hold.
    func releaseForPage(_ page: NSView) {
        guard self.page === page || self.page == nil else { return }
        zone.at = nil
        setHeld(false)
    }
}
