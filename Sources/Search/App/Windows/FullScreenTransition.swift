import AppKit

/// The window's delegate in front of SwiftUI's, kept and forwarded to: it
/// asks about unsaved Markdown drafts before the window closes.
///
/// It once ran Search's own way into and out of full screen too, the window's
/// frame growing to the screen (#2081). The page could not lay itself out at
/// every step of that and caught up in jumps, torn for a frame, and macOS's
/// buttons went in one frame at the end. Full screen is macOS's own again: it
/// animates a picture of the window, so nothing is laid out half way.
/// FullScreenTransitionTests fails if a custom animation is answered again.
final class FullScreenTransition: NSObject {
    /// The window's delegate before this one, SwiftUI's for its Window scene,
    /// none for the others: told all this one does not answer itself.
    /// Held, not weak: NSWindow notes what its delegate answers when it is
    /// set, and a message on that list with the one behind gone would reach
    /// this one alone and crash. It lives as long as the window, as this does.
    private let inner: NSWindowDelegate?
    @MainActor private weak var windows: Browsers?

    private init(forwarding delegate: NSWindowDelegate?) {
        inner = delegate
        super.init()
    }

    /// Puts a transition in as `window`'s delegate, the one there before
    /// kept behind it. Asked again it leaves the window as it is.
    @MainActor static func adopt(_ window: NSWindow, in windows: Browsers) {
        if let current = window.delegate as? FullScreenTransition {
            current.windows = windows
            return
        }
        let transition = FullScreenTransition(forwarding: window.delegate)
        transition.windows = windows
        // The window holds its delegate weakly: the window keeps this alive.
        objc_setAssociatedObject(window, associatedObjectKey(FullScreenTransition.self), transition, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        window.delegate = transition
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (inner?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if let inner, inner.responds(to: selector) { return inner }
        return super.forwardingTarget(for: selector)
    }
}

extension FullScreenTransition: NSWindowDelegate {
    @MainActor func windowShouldClose(_ window: NSWindow) -> Bool {
        guard inner?.windowShouldClose?(window) ?? true else { return false }
        guard let browser = windows?.browser(for: window) else { return true }
        return Tab.reviewMarkdownChanges(in: ([browser] + OneWindow.siblings(of: browser)).flatMap(\.tabsWithMarkdownDrafts))
    }
}
