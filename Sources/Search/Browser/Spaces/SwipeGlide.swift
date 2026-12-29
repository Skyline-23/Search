import AppKit
import Combine
import QuartzCore

/// The rows carried the rest of the way into place after a space has come
/// — let go of mid-swipe, or with ⌃1–⌃9 — on a spring, a frame at a time,
/// set as the fingers set them. Not a SwiftUI animation: in one, the rows
/// just given another space's tabs (Browser.rowKey) were caught changing —
/// their titles faded over, and the ground of the tab in front glided after
/// its row, out of step with it.
///
/// Critically damped, as Arc's and Dia's spaces move: under way gently with
/// ⌃1–⌃9, or on at the fingers' own speed as they let go, slowing into place
/// and never past it, settled in about a fifth of a second. Eased out over
/// a fixed 0.22 s, it set off at its fastest whatever the fingers had been
/// doing, and the rows whipped across rather than travelled.
@MainActor
final class SwipeGlide: NSObject {
    private weak var owner: Player?

    private let browser: Browser
    private var from: CGFloat
    private var to: CGFloat
    private let speed: CGFloat?
    enum Phase { case halfway, landing, finished }
    private let progress = PassthroughSubject<Phase, Never>()
    var phases: AnyPublisher<Phase, Never> { progress.eraseToAnyPublisher() }
    private var observation: AnyCancellable?
    private var crossedHalf = false
    /// At landing, the incoming space takes the real row and resets its offset.
    private var landing: CGFloat?
    private var began: CFTimeInterval?
    private var stepped: CFTimeInterval = 0
    private var link: CADisplayLink?
    /// Steps it on when no frame comes: a window that isn't drawn — a hidden
    /// one, as the bench's — gets none, and the rows stayed out of place.
    private var watch: Timer?
    /// Preference key for Settings › Appearance › Motion › Snappier space switches (#2216).
    nonisolated static let snappyKey = "motion.snappySpaces"

    /// How quickly the spring pulls, a second: most of the way in a tenth
    /// of a second, within a point of its place in a fifth. At 20, a slide
    /// took 0.4 s, and at 26 a third of a second: it felt slow, and the
    /// next stroke often had to wait for it.
    nonisolated static let defaultPull: Double = 34
    nonisolated static let snappyPull: Double = 42
    nonisolated static let defaultKick: Double = 0.5
    nonisolated static let snappyKick: Double = 0.8

    /// Spring stiffness `w` and starting velocity `v0` for a glide of distance `x0`.
    /// Trackpad swipes (`speed != nil`) always keep the default spring; click and
    /// key switches (`speed == nil`) use the tighter spring when `snappy` is on (#2216).
    nonisolated static func spring(x0: Double, speed: CGFloat?, snappy: Bool) -> (w: Double, v0: Double) {
        if let speed {
            return (defaultPull, Double(speed))
        }
        let w = snappy ? snappyPull : defaultPull
        let kick = snappy ? snappyKick : defaultKick
        return (w, -kick * w * x0)
    }

    /// Remaining distance at elapsed time `t` along the critically-damped spring.
    nonisolated static func offset(at t: Double, x0: Double, speed: CGFloat?, snappy: Bool) -> Double {
        let (w, v0) = spring(x0: x0, speed: speed, snappy: snappy)
        let x = (x0 + (v0 + w * x0) * t) * exp(-w * t)
        return x * x0 < 0 ? 0 : x
    }

    init(_ browser: Browser, to: CGFloat, speed: CGFloat? = nil, landing: CGFloat? = nil) {
        self.browser = browser
        from = browser.spaceSwipe
        self.to = to
        self.speed = speed
        self.landing = landing
    }

    /// One input stream controls one slide across the windows it can
    /// rehost. Another registry cannot finish or rebase that slide.
    @MainActor
    final class Player {
        fileprivate var current: SwipeGlide?

        /// How many slides have set off, for the bench ("spacestroke").
        private(set) var started = 0

        /// Connect the observer before playback. A view without a window
        /// reaches its destination immediately, on the same call.
        func play(_ glide: SwipeGlide, observing subscription: AnyCancellable? = nil) {
            stop()
            started += 1
            let browser = glide.browser
            glide.from = browser.spaceSwipe
            glide.observation = subscription
            guard let view = browser.window?.contentView else {
                glide.finish()
                return
            }
            glide.owner = self
            current = glide
            let link = view.displayLink(target: glide, selector: #selector(SwipeGlide.frame(_:)))
            // As fast as the screen goes, for the moment it lasts:
            // left to choose, the system stepped it at 60 or less on a 120 Hz
            // screen, and the rows moved in visible steps.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            glide.link = link
            link.add(to: .main, forMode: .common)
            let watch = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak glide] _ in
                MainActor.assumeIsolated {
                    guard let glide, CACurrentMediaTime() - glide.stepped > 0.05 else { return }
                    glide.step(at: CACurrentMediaTime())
                }
            }
            glide.watch = watch
            RunLoop.main.add(watch, forMode: .common)
        }

        /// The fingers have the rows now, or another slide does: this one
        /// done at once, where it was going — a space on its way in comes.
        func stop() {
            guard let glide = current else { return }
            current = nil
            glide.end()
            glide.finish()
        }

        /// No slide under way.
        var idle: Bool { current == nil }

        /// The fingers have the rows: this one stopped where it had them, and
        /// nothing more done.
        func pause() {
            let glide = current
            current = nil
            glide?.end()
            glide?.progress.send(completion: .finished)
            glide?.observation = nil
        }

        /// The rows' place moved by `shift` under it, the same frame as the
        /// rows: a space taken while it slides (SpaceSwipe.land).
        func rebase(by shift: CGFloat) {
            guard let glide = current else { return }
            glide.from += shift
            glide.to += shift
        }
    }

    /// Each milestone fires once, including when the next gesture finishes
    /// a slide early. Let a replacement slide keep control of its own row.
    private func crossHalf() {
        guard !crossedHalf else { return }
        crossedHalf = true
        progress.send(.halfway)
    }

    private func land() {
        guard let landing else { return }
        self.landing = nil
        to = landing
        progress.send(.landing)
    }

    private func finish() {
        crossHalf()
        land()
        browser.spaceSwipe = to
        progress.send(.finished)
        progress.send(completion: .finished)
        observation = nil
    }

    private func end() {
        link?.invalidate()
        watch?.invalidate()
    }

    @objc private func frame(_ link: CADisplayLink) { step(at: link.timestamp) }

    private func step(at now: CFTimeInterval) {
        guard owner?.current === self else { return }
        stepped = CACurrentMediaTime()
        // Timed from the first frame, not from the call: the frame that
        // brings a space comes late, and timed from before it, the rows
        // jumped most of the way in at once.
        let began = self.began ?? now
        self.began = began
        let t = now - began
        // How far from its place, and how fast it closes in: x(t) =
        // (x0 + (v0 + ωx0)t)e^(−ωt), its speed (v0 − ω(v0 + ωx0)t)e^(−ωt).
        // Not set off by the fingers (⌃1–⌃9, the menu, the mouse's
        // buttons): under way at once, gently. From rest, the first moment
        // barely moved and the key seemed not to have been taken; at the
        // spring's whole pace, the rows whipped off.
        let x0 = Double(from - to)
        let (w, v0) = Self.spring(x0: x0, speed: speed, snappy: browser.prefs.snappySpaces)
        let fade = exp(-w * t)
        var x = (x0 + (v0 + w * x0) * t) * fade
        let v = (v0 - w * (v0 + w * x0) * t) * fade
        // A flick faster than the spring would have it goes all the way and
        // stops there, rather than past its place and back.
        if x * x0 < 0 { x = 0 }
        if abs(x) <= abs(x0) / 2 {
            crossHalf()
            guard owner?.current === self else { return }
        }
        if abs(x) < 3 {
            land()
            guard owner?.current === self else { return }
        }
        browser.spaceSwipe = to + CGFloat(x)
        guard x == 0 || (abs(x) < 1 && abs(v) < 30) || t > 0.8 else { return }
        end()
        if owner?.current === self { owner?.current = nil }
        finish()
    }
}
