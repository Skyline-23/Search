import SwiftUI

// One spring for anything that moves between two places, one for anything that
// arrives or leaves. Using the same two everywhere is most of why a thing feels
// like a single piece of software rather than a pile of views.
/// The decisions shared by AppKit and SwiftUI. Each one asks only for
/// inputs it uses. Hundreds of tab rows can request a quick fade without
/// consulting the battery, thermal state or the settings domain.
struct TransitionPolicy {
    var instant: Bool
    var reduceMotion: Bool
    var reduced: Bool { instant || reduceMotion }

    func seconds(_ value: TimeInterval) -> TimeInterval { instant ? 0 : value }
    func timed(_ animation: Animation) -> Animation? { instant ? nil : animation }

    func glide(light: @autoclosure () -> Bool) -> Animation? {
        let spring = Motion.glideSpring
        return reduced ? nil : light() ? .easeOut(duration: 0.16)
            : .spring(response: spring.response, dampingFraction: spring.damping)
    }

    func settle(light: @autoclosure () -> Bool) -> Animation? {
        reduced ? nil : light() ? .easeOut(duration: 0.16) : .spring(response: 0.30, dampingFraction: 0.86)
    }

    var quick: Animation? { reduced ? nil : .easeOut(duration: 0.14) }

    func folding(out: Bool, slide: @autoclosure () -> TimeInterval?) -> Animation? {
        guard !reduced else { return nil }
        if let slide = slide() {
            return out ? .easeOut(duration: slide) : .easeIn(duration: slide)
        }
        let spring = Motion.fold(out: out)
        return .spring(response: spring.response, dampingFraction: spring.damping)
    }
}

// When macOS Reduce Motion is on in System Settings, or Reduce animations in
// Search's own, transitions become immediate so the interface does not jump
// or slide.
@MainActor
final class Motion {
    protocol System: Sendable {
        @MainActor var reduceMotion: Bool { get }
        @MainActor var conservePower: Bool { get }
    }

    /// Standalone views can render without a desktop or a window registry.
    struct Fixed: System {
        let reduceMotion: Bool
        let conservePower: Bool
    }

    private let system: any System

    nonisolated init(system: any System) {
        self.system = system
    }

    /// Whether interface transitions should be immediate, following the
    /// Mac's own accessibility setting or Search's Reduce animations.
    private var transitions: TransitionPolicy {
        TransitionPolicy(instant: instant, reduceMotion: !instant && systemReducesMotion)
    }

    var reduced: Bool { transitions.reduced }

    /// Mouse wheel smoothing has its own opt-in and follows the Mac's
    /// accessibility preference even when app transitions are immediate.
    var systemReducesMotion: Bool { testReduceMotion ?? system.reduceMotion }

    /// A test run's stand-in for the Mac's Reduce Motion, so what Reduce
    /// animations does alone can be seen on a Mac that has it on.
    var testReduceMotion: Bool?

    /// Settings › Appearance › Reduce animations, for Search alone: every
    /// transition is immediate, as under Reduce Motion, and so are the fades
    /// Reduce Motion keeps. The tab ⌘1–⌘9 picks is lit at once, the page
    /// shows at once, a panel is there or gone. Kept here rather than read
    /// from the settings each time, since quick is asked for in nearly every
    /// row's body; Preferences sets it as it reads and writes the switch.
    var instant = false

    nonisolated static let instantKey = "motion.instant"

    /// `seconds`, or none with Reduce animations on: for the fades that run
    /// on a length of their own rather than on the animations below.
    func seconds(_ seconds: TimeInterval) -> TimeInterval {
        TransitionPolicy(instant: instant, reduceMotion: false).seconds(seconds)
    }

    /// `animation`, or none with Reduce animations on, the same way.
    func timed(_ animation: Animation) -> Animation? {
        TransitionPolicy(instant: instant, reduceMotion: false).timed(animation)
    }

    /// Whether the Mac is short of power: Low Power Mode is on, or it is hot
    /// enough that macOS is holding its processors back. Then the two springs
    /// below become a short ease-out. A spring keeps moving long after it
    /// looks done: glide takes about 0.5 s to settle, 30 frames that SwiftUI
    /// works out one by one on the main thread, which is the thread a busy or
    /// slowed Mac takes time from first, and every frame it misses shows as a
    /// stutter. 0.16 s is 10 frames, and is over before a missed one shows.
    /// Read at the moment something moves, so it follows the switch at once.
    /// Unless it is turned off in Settings › General (Preferences.lightMotion).
    var light: Bool {
        guard lightOn else { return false }
        return system.conservePower
    }

    /// The switch itself: on for everyone who never touched it (Drice, 25
    /// Nov 2026), as Preferences reads it.
    var lightOn = true

    nonisolated static let lightKey = "motion.light"

    /// Glide's spring, for Core Animation to run it too (PaneStage).
    nonisolated static let glideSpring = (response: 0.34, damping: 0.82)

    var glide: Animation? { transitions.glide(light: light) }
    var settle: Animation? { transitions.settle(light: light) }
    var quick: Animation? { transitions.quick }

    /// The column's turn between titles and icons only (⌘S). Glide's spring
    /// took half a second, sixty frames of the window laid out again on the
    /// main thread: three spaces of 25 tabs missed every other frame at
    /// 120 Hz, and a press cost 570 ms of it. 0.14 s turns in 345 ms and
    /// stalls for half as long, in the time Arc slides its sidebar 90% of
    /// the way.
    var turn: Animation? { transitions.quick }

    /// How far a tab gives while it is pressed (see Give): enough to feel
    /// under the pointer, about 3 points on a pill and 7 on a column row.
    nonisolated static let give: CGFloat = 0.97

    /// The folded column or strip coming out over the page, and going back.
    /// On glide it was slow both ways, next to Arc and Dia timed frame by
    /// frame on the same Mac: each slides its sidebar 90% of the way out in
    /// about 95ms and back in about 70ms, where glide took over 200ms. These
    /// match them. Going in is damped all the way, since nothing is arriving
    /// to settle. Fold.slide moves the window's buttons on the same numbers,
    /// in Core Animation's terms.
    nonisolated static func fold(out: Bool) -> (response: Double, damping: Double) {
        out ? (0.14, 0.86) : (0.13, 1)
    }

    /// How long the folded column takes to slide back in, or fade, and
    /// is still over the page: the spring's response (Motion.fold) runs a
    /// little past it.
    var columnAway: TimeInterval {
        if reduced { return 0 }
        if fadesColumn { return Self.fade }
        return slide(out: false) ?? 0.2
    }

    func folding(out: Bool) -> Animation? {
        transitions.folding(out: out, slide: slide(out: out))
    }

    /// Settings › Appearance › Slide the column in and out: the column comes
    /// out on an ease-out and goes back on an ease-in, over this long, as
    /// Arc's does, rather than on the short springs above. Nil when off.
    func slide(out: Bool) -> TimeInterval? {
        guard slides else { return nil }
        return out ? 0.26 : 0.22
    }

    var slides = false
    nonisolated static let slidesKey = "sidebar.slides"

    /// Slide the column in and out with the Mac's Reduce Motion on: the
    /// column fades in place where it would slide, as Apple's own sidebars
    /// do under Reduce Motion, rather than doing nothing at all, which read
    /// as a switch that does nothing. Search's own Reduce animations still
    /// means at once (see `instant`).
    var fadesColumn: Bool {
        !instant && slide(out: true) != nil
            && systemReducesMotion
    }

    /// That fade's length.
    nonisolated static let fade: TimeInterval = 0.2
    nonisolated static let spaceFade: TimeInterval = 0.15
}

// Standalone views (e.g. a sizing probe) receive independent, inert inputs.
// A hosted view reads its application's policy even from an event that
// outlives a particular evaluation of body.
private struct MotionKey: EnvironmentKey {
    static var defaultValue: Motion {
        Motion(system: Motion.Fixed(reduceMotion: false, conservePower: false))
    }
}

extension EnvironmentValues {
    var searchMotion: Motion {
        get { self[MotionKey.self] }
        set { self[MotionKey.self] = newValue }
    }
}
