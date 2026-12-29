import AppKit
import Combine
import SwiftUI

/// Subscribe only while smoothing is enabled and a settings view is
/// attached. Several sections in one application share one local monitor.
@MainActor
final class SettingsWheel {
    let events: AnyPublisher<WindowInput.Event, Never>
    let motion: Motion

    init(input: WindowInput, motion: Motion) {
        self.motion = motion
        events = input.publisher(matching: .scrollWheel).share().eraseToAnyPublisher()
    }
}

/// Where a scroll view was read to, said as it moves and given back when
/// the view is drawn again. A Settings tab is drawn only while it is the
/// tab on screen: gone to another tab and back, it was a new scroll view,
/// at its top, however far down the section had been read (reported by
/// email). Put in the scroll view's content, as its background: the scroll
/// view SwiftUI draws on the Mac is an NSScrollView, found from here.
struct ScrollKept: NSViewRepresentable {
    /// How far down it was, to go back to as it appears.
    let offset: CGFloat?
    /// Each move, with how far down it is now.
    let positions: PassthroughSubject<CGFloat, Never>
    var wheel: SettingsWheel?

    func makeNSView(context: Context) -> ScrollKeeper {
        let keeper = ScrollKeeper()
        keeper.pending = offset
        keeper.positions = positions
        keeper.source = wheel
        return keeper
    }

    func updateNSView(_ keeper: ScrollKeeper, context: Context) {
        keeper.positions = positions
        keeper.source = wheel
    }

    static func dismantleNSView(_ keeper: ScrollKeeper, coordinator: ()) {
        keeper.stop()
    }
}

final class ScrollKeeper: NSView {
    /// The place to go back to, until it has been gone to.
    var pending: CGFloat?
    var positions: PassthroughSubject<CGFloat, Never>?
    private weak var clip: NSClipView?
    private var watching: AnyCancellable?
    private var layoutPass: AnyCancellable?
    private var deadline: AnyCancellable?
    /// Set while the place is given back, so the scroll view's own moves
    /// on the way (laid out at its top first) aren't kept over it.
    private var restoring = false
    /// Smooth scrolling with a mouse wheel, here as on a page (WheelGlide).
    var source: SettingsWheel? {
        didSet { if oldValue !== source { followWheel() } }
    }
    private var wheel: AnyCancellable?
    private var steps: AnyCancellable?
    private var glider: WheelGlide?

    private func followWheel() {
        stopWheel()
        guard let source, window != nil else { return }
        let glide = WheelGlide(self)
        glider = glide
        steps = glide.events.sink { [weak self] event in
            // Deliver directly so the step never returns to the monitor.
            self?.enclosingScrollView?.scrollWheel(with: event)
        }
        wheel = source.events.sink { [weak self, weak glide, motion = source.motion] input in
            let event = input.value
            guard !input.consumed, let self, let scroll = self.enclosingScrollView,
                  let window = self.window, event.window === window,
                  scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) else { return }
            if glide?.take(event, motion: motion) == true { input.consume() }
        }
    }

    private func stopWheel() {
        wheel = nil
        steps = nil
        glider?.stop()
        glider = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return stop() }
        guard let scroll = enclosingScrollView else { return }
        attach(to: scroll.contentView)
        followWheel()
        // A turn later, once SwiftUI has laid the content out: before that
        // the document has no height to go down into.
        layoutPass = Just(()).receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.restore() }
        // A place the content no longer reaches (a folded Advanced) is
        // given up soon, as far as it went, so the reader's scrolling counts.
        deadline = Just(()).delay(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.settle() }
    }

    override func layout() {
        super.layout()
        // The content may come taller a layout or two later (a section's
        // rows read as it appears): the place is tried again until reached.
        if pending != nil { restore() }
    }

    private func attach(to clip: NSClipView) {
        guard self.clip !== clip else { return }
        stop()
        self.clip = clip
        clip.postsBoundsChangedNotifications = true
        watching = NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification)
            .sink { [weak self, weak clip] note in
                if let clip, note.object as? NSClipView === clip { self?.clipMoved() }
            }
    }

    private func clipMoved() {
        guard !restoring, pending == nil, let clip else { return }
        positions?.send(max(0, clip.bounds.origin.y))
    }

    /// Back to the place kept, as far as the content now reaches.
    func restore() {
        guard let wanted = pending, let clip, let scroll = enclosingScrollView,
              let document = scroll.documentView else { return }
        guard wanted > 0 else { pending = nil; return }
        let reach = max(0, document.frame.height - clip.bounds.height)
        guard reach > 0 else { return }
        restoring = true
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(wanted, reach)))
        scroll.reflectScrolledClipView(clip)
        restoring = false
        if reach >= wanted { pending = nil }
    }

    /// Reached as far as it can: what the content holds now is where it
    /// stays, so a later move is the reader's own.
    func settle() { pending = nil }

    func stop() {
        layoutPass = nil
        deadline = nil
        watching = nil
        stopWheel()
        clip = nil
    }
}
