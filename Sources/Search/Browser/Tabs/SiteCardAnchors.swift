import SwiftUI

/// Positions are in one window's coordinates. A tab moving to a
/// different window cannot use an old position to open its site card.
@MainActor
final class SiteCardAnchors {
    /// A pin drawn as a square has no address to open, so the card hangs
    /// from the square itself (idea 1081): where each square is in its
    /// window, from the top left, as the square last measured itself.
    /// Kept as a place rather than as a view of the square's own: SwiftUI
    /// let go of those views as it drew the squares again — for a pin
    /// brought back at launch, the one you are on, or one put down — and
    /// Site Information… did nothing on them (idea 1118).
    private var squares: [Tab.ID: (frame: CGRect, owner: UUID)] = [:]
    /// Where each row is, the same way: only a tab's glance hangs from
    /// one (PinPreview.swift, #1834). Kept apart from the squares, as
    /// Site Information… on a row opens under its address instead.
    private var rows: [Tab.ID: (frame: CGRect, owner: UUID)] = [:]
    /// What the card hangs from under a square: a view of no size to speak
    /// of, never hit, moved onto the square each time.
    private var mark: NSView?

    /// The square's place in `window`, made into a view the card can hang
    /// from; nil when the square isn't drawn there.
    func square(for id: Tab.ID, in window: NSWindow?) -> NSView? {
        spot(squares[id]?.frame, in: window)
    }

    /// A tab's square, or its row: what its glance hangs from.
    func pin(for id: Tab.ID, in window: NSWindow?) -> NSView? {
        square(for: id, in: window) ?? spot(rows[id]?.frame, in: window)
    }

    private func spot(_ frame: CGRect?, in window: NSWindow?) -> NSView? {
        guard let window, let content = window.contentView, let frame,
              frame.width > 0, frame.height > 0 else { return nil }
        let rect = content.isFlipped ? frame
            : CGRect(x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width, height: frame.height)
        guard content.bounds.intersects(rect) else { return nil }
        let view = mark ?? Spot()
        mark = view
        if view.superview !== content { view.removeFromSuperview(); content.addSubview(view) }
        view.frame = rect
        return view
    }

    /// Whether `id` has a square drawn somewhere to hang the card from.
    func hasSquare(_ id: Tab.ID) -> Bool { squares[id] != nil }

    /// On a pin's square (or a tile of the column of icons): says where it
    /// is, for its card. The map of every space's rows draws the squares
    /// too, and leaves this out.
    struct Square: ViewModifier {
        let anchors: SiteCardAnchors
        let id: Tab.ID
        /// Off for a square only drawn, as another space's are.
        var on = true
        /// A pinned row rather than a square.
        var row = false
        @State private var registration: Registration?

        // A space can put a different tab at exactly the same place.
        private struct Position: Equatable {
            let owner: ObjectIdentifier
            let id: Tab.ID
            let row: Bool
            let frame: CGRect
        }

        private func update(_ position: Position?) {
            if registration == nil, position != nil { registration = Registration() }
            registration?.update(position, in: anchors)
        }

        /// Keep the binding off the view's invalidation path. The new
        /// tile can appear before the old one finishes disappearing.
        @MainActor
        private final class Registration {
            private let token = UUID()
            private weak var owner: SiteCardAnchors?
            private var registered: Tab.ID?
            private var row = false

            func update(_ position: Position?, in anchors: SiteCardAnchors) {
                if owner !== anchors || registered != position?.id || row != position?.row {
                    if let id = registered, let owner {
                        if row {
                            if owner.rows[id]?.owner == token { owner.rows[id] = nil }
                        } else if owner.squares[id]?.owner == token { owner.squares[id] = nil }
                    }
                    owner = anchors
                    registered = position?.id
                    row = position?.row ?? false
                }
                guard let position else { return }
                if row { anchors.rows[position.id] = (position.frame, token) }
                else { anchors.squares[position.id] = (position.frame, token) }
            }
        }

        func body(content: Content) -> some View {
            content
                // With tab previews off, a loose row has no card. Reading
                // its global frame would track every step of the scroll.
                .onGeometryChange(for: Position?.self) { [on, id, row, owner = ObjectIdentifier(anchors)] proxy in
                    on ? Position(owner: owner, id: id, row: row, frame: proxy.frame(in: .global)) : nil
                } action: { update($0) }
                .onDisappear { update(nil) }
        }
    }

    private final class Spot: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
