import AppKit
import SwiftUI

extension View {
    /// `.popover(isPresented:arrowEdge:)`, hung as PopoverSide says. It
    /// opens once this view is in its window, so there is something to
    /// measure: a popover asked for with the view, as a group's name is with
    /// the group, would otherwise be placed before the view had a place.
    package func popover<Content: View>(isPresented: Binding<Bool>, hangingFrom edge: Edge,
                                        @ViewBuilder content: () -> Content) -> some View {
        // Keep closed rows cheap, without storing a builder that captures
        // the button or the panel containing it.
        let popup = isPresented.wrappedValue ? content() : nil
        return modifier(HangingPopover(isPresented: isPresented, edge: edge, popup: popup))
    }
}

private struct HangingPopover<Popup: View>: ViewModifier {
    @Binding var isPresented: Bool
    let edge: Edge
    let popup: Popup?
    @State private var spot = Spot()
    @State private var placed = false

    func body(content: Content) -> some View {
        let open = isPresented && placed && popup != nil
        let hang = spot.hang(open: open, asked: edge)
        return content
            .background(Holder(spot: spot, placed: $placed))
            .popover(isPresented: Binding(get: { open }, set: { isPresented = $0 }),
                     attachmentAnchor: hang.anchor, arrowEdge: hang.edge) { popup }
    }

    /// The view measured, and where the popover hangs, chosen as it opened:
    /// held while it's up, so a window moved under it doesn't send it
    /// sliding or round to another side.
    final class Spot {
        weak var view: NSView?
        private var held: (anchor: PopoverAttachmentAnchor, edge: Edge)?

        @MainActor func hang(open: Bool, asked: Edge) -> (anchor: PopoverAttachmentAnchor, edge: Edge) {
            guard open else { held = nil; return (.rect(.bounds), asked) }
            if let held { return held }
            var hang: (anchor: PopoverAttachmentAnchor, edge: Edge) = (.rect(.bounds), asked)
            if let view, view.window != nil, view.bounds.width > 0, view.bounds.height > 0 {
                let place = PopoverSide.placement(of: view.bounds, in: view, beside: asked == .leading || asked == .trailing)
                switch place.turn {
                case .none: break
                case .above: hang.edge = .top
                case .under: hang.edge = .bottom
                }
                // In screen points, y up; SwiftUI's own are y down. Never
                // off the view: SwiftUI's popover hung from a rect wholly
                // outside it shows nothing and lets go of its flag at once
                // (#1460, the puzzle 26 points wide in the screen's corner,
                // moved 29).
                let move = PopoverSide.kept(place.move, on: view.bounds.size)
                if move != .zero {
                    hang.anchor = .rect(.rect(CGRect(origin: CGPoint(x: move.dx, y: -move.dy), size: view.bounds.size)))
                }
            }
            held = hang
            return hang
        }
    }

    private struct Holder: NSViewRepresentable {
        let spot: Spot
        @Binding var placed: Bool

        func makeNSView(context: Context) -> Watched {
            let view = Watched()
            spot.view = view
            view.placed = $placed
            return view
        }

        func updateNSView(_ view: Watched, context: Context) {
            spot.view = view
            view.placed = $placed
        }

        static func dismantleNSView(_ view: Watched, coordinator: ()) {
            view.placed = nil
        }
    }

    final class Watched: NSView {
        var placed: Binding<Bool>?

        /// Only there to be measured: a click, a right-click above all,
        /// goes to what it sits behind (a group's name has its menu).
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Wait for layout. A view dismantled in this pass no longer
            // has a binding and cannot close a replacement popover.
            DispatchQueue.main.async { [weak self] in
                guard let self, let placed else { return }
                placed.wrappedValue = window != nil
            }
        }
    }
}
