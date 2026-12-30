import Combine
import Foundation

/// On a test run, keep only the layout that belongs to this window.
/// The sidebar, its address line and offscreen folder probes all use
/// the same coordinate owner. Changes never invalidate the SwiftUI tree.
@MainActor
final class ColumnProbe {
    /// Width samples arrive only in the window being measured. A nil
    /// sample releases its edge without touching a second window.
    let edgeWidths = PassthroughSubject<CGFloat?, Never>()
    let tiles = IconTiles()
    let homes = PinIconHome.Spots()
    var measured: [String: CGFloat] = [:]
    var liveRows: [UUID: CGRect] = [:]
    var newTabRow: CGRect?
    var namingRow: CGRect?
    var window: [String: CGFloat] = [:]
    var keepLines = 0

    // Kind, depth, title and fold state, plus each row in the list's space.
    var drawnPinLines: [[Any]] = []
    var drawnPinFrames: [UUID: CGRect] = [:]
    var drawnPinTop: CGFloat?

    var address: (label: CGRect, wants: CGFloat)?
    var line: CGRect?
    var look: AddressLine.Look?
}

/// What the tiles say, for the bench (`icons`): where each one is, its
/// tooltip, and whether it is a tile at all. Test runs only.
@MainActor
final class IconTiles {
    /// Each tab's tile as the one that speaks for it last measured it.
    var frames: [Tab.ID: CGRect] {
        owner.compactMapValues { measured[$0]?.frame }
    }
    func tip(for id: Tab.ID) -> String? { owner[id].flatMap { measured[$0]?.tip } }

    var pairs: [Tab.ID: Tab.ID] = [:]
    /// Which of a tab's tiles speaks for it: the one that came last. When a
    /// tab joins a pair or leaves one, the old tile goes as the new comes,
    /// in either order, and keeps reporting while it animates away.
    private var owner: [Tab.ID: UUID] = [:]
    /// What every tile up last said of itself, the old ones included.
    private var measured: [UUID: (frame: CGRect, tip: String)] = [:]

    func frame(of tile: UUID) -> CGRect? { measured[tile]?.frame }

    func appeared(_ id: Tab.ID, tile: UUID) {
        owner[id] = tile
    }

    func seen(_ id: Tab.ID, tile: UUID, frame: CGRect, tip: String) {
        // Measured before it said it appeared: it is the one.
        if owner[id] == nil { owner[id] = tile }
        measured[tile] = (frame, tip)
    }

    func gone(_ id: Tab.ID, tile: UUID) {
        measured[tile] = nil
        guard owner[id] == tile else { return }
        owner[id] = nil
        pairs[id] = nil
    }

    var titles: [Tab.ID: CGRect] = [:]
    var pinTitles: [Tab.ID: CGRect] = [:]

    func clearTitles() {
        titles.removeAll()
        pinTitles.removeAll()
    }
}
