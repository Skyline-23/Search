import AppKit
import Combine
import QuartzCore
import WebGeometry

// A mouse wheel's notches, glided. WebKit on the Mac moves a page the whole
// notch at once — 40 points a line, in one frame — where Chrome eases it over
// a few frames. A trackpad or a mouse that scrolls in points is smooth
// already and is left alone.
//
// Off unless turned on in Settings › Keyboard & Mouse. Each notch is taken
// from the page and given back as small steps in points, driven on display
// vsync with a critically-damped spring so velocity ramps smoothly from zero,
// chains seamlessly across rapid notches, clamps frame-drop spikes on heavy
// pages, and settles cleanly without 1-pixel tail jitter (#1979). With ⌘, ⌃
// or ⌥ held — zooming, as maps and some pages do — the notch goes to the
// page as it came.

@MainActor
final class WheelGlide: NSObject {
    nonisolated static let line = WheelSpring.line

    private weak var view: NSView?
    /// Where a made step goes: straight to what scrolls, past this glide.
    private let steps = PassthroughSubject<NSEvent, Never>()
    var events: AnyPublisher<NSEvent, Never> { steps.eraseToAnyPublisher() }
    /// The notch the steps are made from: its window, place and flags.
    private var template: CGEvent?
    private var spring = WheelSpring()
    private var link: CADisplayLink?
    private var timer: AnyCancellable?
    private var last: CFTimeInterval = 0
    var active: Bool { link != nil || timer != nil }

    init(_ view: NSView) { self.view = view }

    /// Takes a mouse wheel's notch, or says no and leaves it to the page.
    func take(_ event: NSEvent, motion: Motion) -> Bool {
        // Do not let the rest of a mouse notch fight a trackpad gesture (#2821).
        guard !event.hasPreciseScrollingDeltas else { stop(); return false }
        guard event.phase == [], event.momentumPhase == [],
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              !motion.systemReducesMotion,
              let view, let cg = event.cgEvent?.copy()
        else { return false }
        let add = CGVector(dx: event.scrollingDeltaX * Self.line, dy: event.scrollingDeltaY * Self.line)
        guard add.dx != 0 || add.dy != 0 else { return false }
        // A made step must read as a step in points, from the same window
        // and place as the notch; a WebKit or a Mac that reads them some
        // other way gets its notches as they came.
        template = cg
        guard let check = make(0, 3), check.hasPreciseScrollingDeltas, check.scrollingDeltaY == 3,
              check.window === event.window, check.locationInWindow == event.locationInWindow
        else {
            template = nil
            return false
        }
        spring.add(dx: add.dx, dy: add.dy)
        if link == nil, timer == nil {
            last = 0
            // In step with the screen (requesting 120 Hz on ProMotion displays);
            // a window on none, as a hidden probe's, is stepped by a timer instead.
            if view.window?.occlusionState.contains(.visible) == true {
                let link = view.displayLink(target: self, selector: #selector(frame(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                link.add(to: .main, forMode: .common)
                self.link = link
            } else {
                timer = Timer.publish(every: 1.0 / 120, on: .main, in: .common).autoconnect()
                    .sink { [weak self] _ in self?.frame(nil) }
            }
        }
        return true
    }

    /// Stops a glide, as when the page goes.
    func stop() {
        link?.invalidate()
        link = nil
        template = nil
        timer = nil
        last = 0
        spring = WheelSpring()
    }

    @objc private func frame(_ sender: Any?) {
        let displayLink = sender as? CADisplayLink
        let now = displayLink?.timestamp ?? CACurrentMediaTime()
        let dt: CFTimeInterval
        if last == 0 {
            let nominal = displayLink.map { $0.targetTimestamp - $0.timestamp } ?? (1.0 / 120)
            dt = nominal > 0 ? nominal : (1.0 / 120)
        } else {
            dt = now - last
        }
        last = now

        let step = spring.step(dt: dt)
        if step.dx != 0 || step.dy != 0, let event = make(step.dx, step.dy), view != nil {
            steps.send(event)
        }
        if step.settled || view == nil {
            stop()
        }
    }

    /// The notch made a step of dx, dy points, as a mouse that scrolls in
    /// points sends it. The point deltas go last: setting the line or fixed
    /// deltas after them clears what NSEvent reads.
    private func make(_ dx: CGFloat, _ dy: CGFloat) -> NSEvent? {
        guard let cg = template?.copy() else { return nil }
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(dy.sign == .minus ? -1 : dy == 0 ? 0 : 1))
        cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(dx.sign == .minus ? -1 : dx == 0 ? 0 : 1))
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(dy) / 10)
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(dx) / 10)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        return NSEvent(cgEvent: cg)
    }
}
