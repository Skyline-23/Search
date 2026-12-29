import AppKit
import Combine

extension Browser {
    /// The window's own corners square (Preferences.squareFolded): from the
    /// moment ⌘S gives the page the column's room until the column is back,
    /// and not with the window filling the screen, where it has none.
    var squareCorners: Bool {
        prefs.squareFolded && prefs.sidebar && !isPopup && !fullScreen && (folded || foldingAway)
    }
}

/// The window's own corners, squared while ⌘S has the column folded away and
/// the page reaches every edge of the window (Settings › Appearance › Window
/// › The column › Square window corners with the column folded away).
///
/// macOS has no public way to change them. AppKit's own `_setCornerRadius:`
/// does it, and the window server takes the new shape at once: about a tenth
/// of a millisecond a step, so the radius is walked there frame by frame
/// rather than jumped. Zero reads as "the system's own", so square is a
/// radius too small to see. A macOS without the call keeps its corners.
@MainActor
final class WindowCorners {
    /// Too small to see, and not zero, which AppKit reads as its default.
    private static let flat: Double = 0.01
    /// About as long as the column takes to go or come (Motion.fold).
    private static let duration: TimeInterval = 0.18

    private static let getter = NSSelectorFromString("_cornerRadius")
    private static let setter = NSSelectorFromString("_setCornerRadius:")
    private typealias Get = @convention(c) (AnyObject, Selector) -> Double
    private typealias Set = @convention(c) (AnyObject, Selector, Double) -> Void

    /// Remember the first system radius only for the window we measured.
    /// The next window can reuse its address and have a different radius.
    private weak var owner: NSWindow?
    private var natural: Double?
    private var walk: AnyCancellable?

    func set(_ window: NSWindow?, square: Bool, animated: Bool, reduced: Bool) {
        guard let window, window.responds(to: Self.getter), window.responds(to: Self.setter) else { return }
        if owner !== window {
            walk = nil
            natural = nil
            owner = window
        }
        let now = Self.radius(of: window)
        if natural == nil {
            // Square already, and not by us: nothing to give back later.
            guard now > Self.flat else { return }
            natural = now
        }
        guard let round = natural else { return }
        let target = square ? Self.flat : round
        walk = nil
        guard abs(now - target) > 0.001 else { return }
        guard animated, !reduced else {
            Self.apply(target, to: window)
            return
        }
        let began = ProcessInfo.processInfo.systemUptime
        walk = Timer.publish(every: 1.0 / 120, on: .main, in: .common).autoconnect()
            .sink { [weak self, weak window] _ in
                guard let self else { return }
                guard let window else { self.walk = nil; return }
                let t = min(1, (ProcessInfo.processInfo.systemUptime - began) / Self.duration)
                let eased = 1 - pow(1 - t, 3)
                Self.apply(now + (target - now) * eased, to: window)
                if t >= 1 { self.walk = nil }
            }
    }

    /// The system's window radius, read once from a window never shown.
    static let system: Double = {
        let probe = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: true)
        probe.isReleasedWhenClosed = false
        return radius(of: probe)
    }()

    /// The radius AppKit has for the window now; 0 on a macOS without the call.
    static func radius(of window: NSWindow) -> Double {
        guard window.responds(to: getter) else { return 0 }
        return unsafeBitCast(window.method(for: getter), to: Get.self)(window, getter)
    }

    private static func apply(_ radius: Double, to window: NSWindow) {
        unsafeBitCast(window.method(for: setter), to: Set.self)(window, setter, radius)
    }
}
