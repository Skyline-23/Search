import Combine
import SwiftUI

/// One strip owns the hold. A burst of closes keeps the first width
/// under the pointer until half a second after the last close (#1512).
@MainActor
final class StripWidthHold: ObservableObject {
    @Published private(set) var width: CGFloat?
    private var release: AnyCancellable?

    func hold(_ value: CGFloat, motion: Motion) {
        if width == nil { width = value }
        release = Just(())
            .delay(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] in
                withAnimation(motion.settle) { self?.width = nil }
            }
    }
}

/// The same gesture can come from a cross, the middle button or a menu.
/// A space preview never borrows a live strip's hold or its closing action.
enum TabClosing {
    case direct
    case inactive
    case leading(Tab)
    case strip(StripWidthHold, CGFloat)

    @MainActor
    func perform(on tab: Tab, in browser: Browser) {
        switch self {
        case .inactive: return
        case .leading(let first): browser.close(first)
        case .direct: browser.close(tab)
        case .strip(let hold, let width):
            hold.hold(width, motion: browser.prefs.motion)
            browser.close(tab)
        }
    }
}
