import Combine
import SwiftUI

/// The card records identifiers, never a window, a tab or a completion
/// handler. Replacing or dismissing it cancels its sheet and delayed work.
@MainActor
final class SpaceCreation {
    enum Destination {
        case show
        case tab(Tab.ID)
        case selection([Tab.ID])
        case pinFolder(UUID)
        case spread(Tab.ID, source: UUID)
        case bookmarks(UUID, links: [(title: String, url: URL)])
    }

    let destination: Destination
    var display: AnyCancellable?

    init(_ destination: Destination) { self.destination = destination }
}

/// Temporary views and measurements for a space transition. No publication on
/// each trackpad event.
@MainActor
final class SpaceTransition {
    var creation: SpaceCreation?

    /// Releasing a drag can also send a click to a neighbouring button.
    /// Ignore that click in this window only.
    private var lastDrop: TimeInterval = -.infinity

    func dropped(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastDrop = time
    }

    func acceptsClick(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        time - lastDrop > 0.3
    }

    /// The space on its way in while its rows slide into place, before the
    /// column takes it (SpaceSwipe.bring): drawn in the place beside this one.
    var coming: UUID?
    /// The space this window was just brought to from another profile's
    /// window (OneWindow.join), and when: arriving there is a change of
    /// profile, not of space, so its name isn't put up as a switch's is —
    /// the profile's badge says whose it is (idea 1114).
    var quietArrival: (space: UUID, at: Date)?
    /// Where it lies in the map, in pages from this space: next to the
    /// space it came from, wherever it is among the spaces (mapSlot).
    var comingSlot = 0
    /// Its page, in front already in place of this space's (SplitStage).
    var pageAhead: Tab? {
        didSet { if oldValue !== pageAhead { blankFade = nil } }
    }
    /// The fade bringing New Tab in, until it finishes or the preview changes.
    /// A reversal can return to the same tab before its first fade finishes.
    var blankFade: UUID?
    /// Draw the page and its address together, without updating the whole window.
    let aheadDrawn = SwipeSide()
    /// The key each loose row of the column is drawn under (see rowKey).
    var rowKeys: [Tab.ID: Int] = [:]
    var lastRowKey = 0
    /// With profiles in one window, the other profiles' spaces past this
    /// window's first (-1) and last (1), as a swipe draws them (PeekBeyond).
    var beyond: [Int: BeyondPage] = [:]
    /// The last row to own this profile's shared pages, across a visit to
    /// a space with separate sign-ins.
    var sharedPinOwner: UUID?
    /// How far the column's rows have followed two fingers sideways, and
    /// whether the card for a new space stands in for them (see SpaceSwipe).
    /// The distance changes with every event of the swipe, so it is kept
    /// apart, for the views that move with it alone (SwipeShift): published
    /// here, each event drew the whole window again, every row and the menu
    /// bar with it. Which way it goes, which decides whether a neighbour's
    /// rows are drawn, is kept apart too (SwipeSide).
    let offset = SwipeOffset()
    /// The space's colour between two spaces as the rows go (WashMix.swift).
    let washMix = WashMix()
    let swipeSide = SwipeSide()
    /// How far a stroke toward the card for a new space has gone (CardRing).
    let cardPull = CardPull()
    /// Told when a space is drawn out of its order in the map (comingSlot).
    let mapDrawn = SwipeSide()
    /// How far the column's rows are scrolled, in which space, and how far
    /// down the map draws each space's, its tab in front in the middle
    /// (SideBar.mapPage).
    var columnScrolled: (space: UUID, y: CGFloat)?
    /// Where the column's rows are in its view, for the picture ColumnCarry
    /// slides out: only they move, the strip above and the foot below stand
    /// still. Not published: it changes as the rows are laid out, and must
    /// not redraw the window.
    var columnRows: CGRect?
    var mapScrolled: [UUID: CGFloat] = [:]
    /// What the map was last told of the column's scroll (mapScroll).
    var mapDrew: (fits: Bool, scrolled: CGFloat?) = (true, nil)
    /// New Space… sliding the card in (SpaceSwipe.slide): the spaces stop
    /// going round (spacesWrap) until it is up, so the card comes in alone.
    var cardComing = false
    /// The blank tab each space with nothing in front opens on, made when
    /// a swipe first draws it (blankAhead) and taken as it lands (frontBlank).
    var blanksAhead: [UUID: Tab] = [:]
    /// Which way the last change of space went: 1 to the next, -1 back.
    /// Read by the space's icon as the space changes (SpaceDot), which draws
    /// it again then anyway. Published, it drew the whole window again as a
    /// slide began, the page and the toolbar too, before anything moved.
    var step = 1
}
