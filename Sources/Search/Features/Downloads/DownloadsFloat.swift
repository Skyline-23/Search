import AppKit
import Combine
import SwiftUI

// Downloads by its button (Settings › Downloads › Open Downloads): the
// side panel's card, as wide as the panel is and as tall as what it lists,
// up to half the window's height, floating beside the button instead of
// taking room from the page.
// Its own small window, as the site card's is (SiteCard.swift): it never
// takes the keys, so the page keeps them, and a click on the card is only a
// click. It grows in from the button's corner and shrinks back into it,
// fading; at once with Reduce Motion. It goes with a click anywhere else,
// Escape, the button again, or Search going to the back.
@MainActor
final class DownloadsFloat {
    private let input: WindowInput?

    private let motion: Motion

    init(input: WindowInput?, motion: Motion) {
        self.motion = motion
        self.input = input
    }

    /// The parent window retains its child. The panel content can also
    /// refer to this browser, so do not retain the panel back from here.
    private weak var panel: Panel?
    private var presence: Presence?
    /// One on its way out, still fading: taken away at once if another
    /// comes in meanwhile.
    private weak var leaving: Panel?
    private weak var owner: Browser?
    private weak var anchor: NSView?
    private var edge: Edge = .bottom
    /// Beside a button in the window's top half: hanging from the button's
    /// top rather than standing on its bottom (see hangs(button:in:)).
    private var hanging = false
    private var listening = Set<AnyCancellable>()
    private var departure: AnyCancellable?

    /// The edge is relative to the button in its own window.
    func show(_ browser: Browser, from button: NSView, edge: Edge) {
        guard let window = button.window else { return }
        if let shown = owner, shown !== browser { shown.downloadsHanging = false }
        hide()
        owner = browser
        anchor = button
        self.edge = edge
        hanging = Self.hangs(button: window.convertToScreen(button.convert(button.bounds, to: nil)),
                        in: window.convertToScreen(window.contentLayoutRect))

        let presence = Presence()
        let host = FirstClick(rootView: Self.content(browser, edge: edge, hanging: hanging, presence: presence))
        let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The card's own shadow, drawn inside the window's margin, grows
        // and fades with it; the window's would be worked out once, at the
        // card's smallest.
        panel.hasShadow = false
        panel.becomesKeyOnlyIfNeeded = true
        // The window's frame is moved by place() alone, once, animated:
        // the hosting view must not also resize it to the card's ideal size
        // as the list changes, which made the two fight.
        host.sizingOptions = []
        panel.hidesOnDeactivate = true
        panel.appearance = window.appearance
        self.panel = panel
        self.presence = presence
        place()
        window.addChildWindow(panel, ordered: .above)
        // A download coming in or the list cleared: the card's height
        // follows. Published before the change, so measured after it.
        browser.loot.$kept.dropFirst().map { _ in () }
            .merge(with: browser.fetches.$entries.dropFirst().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard self?.presence === presence else { return }
                self?.place(animated: true)
            }
            .store(in: &listening)
        // Draw the first frame at the button before the card grows.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presence === presence else { return }
            withAnimation(motion.settle) { presence.shown = true }
        }

        let center = NotificationCenter.default
        center.publisher(for: NSWindow.didResizeNotification, object: window)
            .sink { [weak self] _ in self?.place() }
            .store(in: &listening)
        center.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in
                self?.owner?.downloadsHanging = false
                self?.hide()
            }
            .store(in: &listening)
        input?.deactivations.sink { [weak self] in self?.owner?.downloadsHanging = false }
            .store(in: &listening)
        input?.publisher(matching: [.leftMouseDown, .rightMouseDown, .keyDown])
            .sink { [weak self] input in self?.dismiss(on: input) }
            .store(in: &listening)
    }

    private func dismiss(on input: WindowInput.Event) {
        guard let panel else { return }
        let event = input.value
        if event.type == .keyDown {
            guard event.keyCode == 53 else { return }
            owner?.downloadsHanging = false
            input.consume()
            return
        }
        guard event.window !== panel else { return }
        if let anchor, event.window === anchor.window,
           anchor.convert(anchor.bounds, to: nil).contains(event.locationInWindow) { return }
        owner?.downloadsHanging = false
    }

    /// Away: shrinking back into the button as it fades, or at once —
    /// another card coming in, a window closing, Reduce Motion.
    private func hide(animated: Bool = false) {
        listening.removeAll()
        departure = nil
        if let leaving { take(leaving) }
        leaving = nil
        if let panel {
            if animated, let presence, let out = motion.quick {
                // Clicks go through it while it fades: it is already gone.
                panel.ignoresMouseEvents = true
                leaving = panel
                withAnimation(out) { presence.shown = false }
                departure = Just(()).delay(for: .milliseconds(160), scheduler: DispatchQueue.main)
                    .sink { [weak self, weak panel] in
                        guard let self, let panel, self.leaving === panel else { return }
                        self.take(panel)
                        self.leaving = nil
                    }
            } else {
                take(panel)
            }
        }
        panel = nil
        presence = nil
        owner = nil
    }

    private func take(_ panel: Panel) {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// Only the one shown for `browser`: another window's card stays.
    func hide(for browser: Browser, animated: Bool = false) {
        guard owner === browser else { return }
        hide(animated: animated)
    }

    /// The card's corner nearest the button, which it grows from. `hanging`:
    /// beside a button high in the window, its top corner on that side.
    static func corner(_ edge: Edge, hanging: Bool = false) -> UnitPoint {
        switch edge {
        case .bottom: return .topTrailing
        case .trailing: return hanging ? .topLeading : .bottomLeading
        case .leading: return hanging ? .topTrailing : .bottomTrailing
        case .top: return .bottomTrailing
        }
    }

    /// Whether a card beside `button` hangs from its top: the button is in
    /// the window's top half, as the doors are in the column of icons under
    /// the lights. Stood on its bottom there, the card rose past the button,
    /// was pushed back down by the window's top and grew from a corner far
    /// below the button. Under or over a button in a row, nothing changes.
    static func hangs(button: NSRect, in window: NSRect) -> Bool {
        button.midY > window.midY
    }

    /// Room around the card, inside its window, for its shadow and for it
    /// to grow into. Toward the button only the gap between them, so the
    /// window, margin and all, reaches the button's edge and never lies over
    /// it to take the click meant for it. None there cut the card's shadow
    /// and edge off flat on that side: its left, beside the column.
    static let margin: CGFloat = 24

    /// What the card keeps from its button, which is also the window's margin
    /// on that side: the card's shadow (radius 9, which reaches about 17 points) fades out inside it.
    /// At the column's 8 points it was cut off flat at the window's edge.
    static let nearGap: CGFloat = 18

    static func insets(_ edge: Edge) -> EdgeInsets {
        let near = nearGap
        return EdgeInsets(top: edge == .bottom ? near : margin, leading: edge == .trailing ? near : margin,
                          bottom: edge == .top ? near : margin, trailing: edge == .leading ? near : margin)
    }

    /// Beside the button, as wide as the side panel and as tall as what it
    /// lists, up to half the window's height: under a button in the row,
    /// its right edge with the button's; beside one at the column's foot,
    /// level with its bottom, on the side away from the column's edge. Kept
    /// inside the window and its screen, and never over the button: short
    /// of room on the button's side, it is smaller rather than pushed back
    /// onto it.
    private func place(animated: Bool = false) {
        guard let panel, let anchor, let window = anchor.window, let owner else { return }
        let gap = Metrics.cardGap
        let button = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        var room = window.convertToScreen(window.contentLayoutRect).insetBy(dx: gap, dy: gap)
        if let screen = window.screen?.visibleFrame { room = room.intersection(screen) }
        let windowHeight = window.contentLayoutRect.height
        let widest = Self.layout(edge: edge, button: button, room: room, width: owner.prefs.sidePanelWidth,
                            windowHeight: windowHeight, hanging: hanging)
        let spot = Self.layout(edge: edge, button: button, room: room, width: owner.prefs.sidePanelWidth,
                          windowHeight: windowHeight, content: Self.height(of: owner, width: widest.card.width),
                          hanging: hanging)
        Self.move(panel, to: spot.window, animated: animated, motion: motion)
    }

    /// One animation of the window's frame, by Core Animation, while the
    /// card inside only follows the window's size: its content has no
    /// animation of its own to compete with it (a height animated by
    /// SwiftUI and a frame set every pass together was the jank).
    static func move(_ panel: NSWindow, to frame: NSRect, animated: Bool, motion: Motion) {
        guard animated, !motion.reduced, panel.isVisible, panel.frame != frame else {
            panel.setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = motion.light ? 0.16 : 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    /// How tall the card would be to show all it lists, at `width`.
    static func height(of browser: Browser, width: CGFloat) -> CGFloat {
        let measure = NSHostingView(rootView: card(browser)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true))
        return measure.fittingSize.height
    }

    /// Where the card goes, and its window with the margin around it, in
    /// screen points. Apart from the window so the rule — never over the
    /// button — can be checked for every edge and every squeeze. `content`:
    /// how tall the card would be to show everything (nil: as tall as it
    /// may be). `hanging`: beside the button, level with its top and going
    /// down, instead of level with its bottom and going up.
    static func layout(edge: Edge, button: NSRect, room: NSRect, width asked: CGFloat,
                       windowHeight: CGFloat, content: CGFloat? = nil,
                       hanging: Bool = false) -> (card: NSRect, window: NSRect) {
        let gap = nearGap
        let least: CGFloat = 120
        var width = min(asked, max(240, room.width))
        // As tall as what it lists, up to half the window; at most, enough
        // for its title, two downloads and its foot in a short window.
        let most = max(170, windowHeight / 2)
        var height = min(content.map { min($0.rounded(.up), most) } ?? most, room.height)
        var card = NSRect.zero
        switch edge {
        case .bottom:
            height = max(least, min(height, button.minY - gap - room.minY))
            card = NSRect(x: button.maxX - width, y: button.minY - gap - height, width: width, height: height)
            card.origin.x = max(min(card.minX, room.maxX - width), room.minX)
        case .top:
            height = max(least, min(height, room.maxY - button.maxY - gap))
            card = NSRect(x: button.maxX - width, y: button.maxY + gap, width: width, height: height)
            card.origin.x = max(min(card.minX, room.maxX - width), room.minX)
        case .trailing:
            width = max(least, min(width, room.maxX - button.maxX - gap))
            card = NSRect(x: button.maxX + gap, y: hanging ? button.maxY - height : button.minY,
                          width: width, height: height)
            card.origin.y = max(min(card.minY, room.maxY - height), room.minY)
        case .leading:
            width = max(least, min(width, button.minX - gap - room.minX))
            card = NSRect(x: button.minX - gap - width, y: hanging ? button.maxY - height : button.minY,
                          width: width, height: height)
            card.origin.y = max(min(card.minY, room.maxY - height), room.minY)
        }
        let edges = insets(edge)
        let window = NSRect(x: card.minX - edges.leading, y: card.minY - edges.bottom,
                            width: card.width + edges.leading + edges.trailing,
                            height: card.height + edges.top + edges.bottom)
        return (card, window)
    }

    /// What the card's window shows: the card, grown and faded by
    /// `presence`, inside the window's margin.
    static func content(_ browser: Browser, edge: Edge, hanging: Bool = false, presence: Presence) -> AnyView {
        AnyView(Arrival(presence: presence, edge: edge, hanging: hanging) { card(browser) })
    }

    /// The side panel's Downloads, as a card.
    static func card(_ browser: Browser) -> some View {
        DownloadsPanel(browser: browser, loot: browser.loot, compact: true,
                       close: Button("Close", systemImage: "xmark") { browser.downloadsHanging = false })
            // As tall as the card, as the side panel's list is.
            .environment(\.asTab, true)
            .environment(\.searchMotion, browser.prefs.motion)
            .background(Palette.ground)
            .modifier(CardEdge(on: true))
    }

    /// Whether the card is in, for it to grow and fade by.
    @MainActor
    final class Presence: ObservableObject {
        @Published var shown = false
    }

    /// The card, grown from its corner by the button and faded in, inside
    /// the window's margin.
    private struct Arrival<Card: View>: View {
        @ObservedObject var presence: Presence
        let edge: Edge
        let hanging: Bool
        @ViewBuilder let card: () -> Card

        var body: some View {
            card()
                .shadow(color: .black.opacity(0.12), radius: 9, y: 3)
                .scaleEffect(presence.shown ? 1 : 0.9, anchor: DownloadsFloat.corner(edge, hanging: hanging))
                .opacity(presence.shown ? 1 : 0)
                .padding(DownloadsFloat.insets(edge))
        }
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    /// Takes the first click though its window never becomes key.
    private final class FirstClick: NSHostingView<AnyView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

/// The button's own view, for the card to stand beside.
struct ButtonSpot: NSViewRepresentable {
    let found: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { found(view) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
