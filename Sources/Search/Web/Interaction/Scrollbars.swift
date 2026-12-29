import AppKit
import Combine
import ObjectiveC

// Scroll bars that fade away when nothing is scrolling, even with System
// Settings › Appearance › Show scroll bars set to Always, or Automatically
// with a mouse plugged in.
//
// Off unless turned on in Settings › Appearance › Window. WebKit draws a
// page's scroll bars in the style AppKit prefers, and asks again when AppKit
// says the style has changed: answered "overlay" for Search alone, pages get
// the Mac's own thin bars, over the page instead of beside it, that come up
// as it scrolls and fade out once it stops. The same goes for Search's own
// lists. Off, the Mac's answer is given as it always was.

@MainActor
final class Scrollbars {
    private var preference: AnyCancellable?
    private var override: AnyCancellable?

    /// Only the application composition connects preferences to AppKit.
    /// A detached preferences model cannot change an unrelated window.
    func follow(_ fade: Published<Bool>.Publisher) {
        preference = fade.removeDuplicates().sink { [weak self] on in self?.apply(on) }
    }

    private func apply(_ on: Bool) {
        guard on else { override = nil; return }
        let selector = #selector(getter: NSScroller.preferredScrollerStyle)
        guard override == nil, let method = class_getClassMethod(NSScroller.self, selector) else { return }
        // AppKit can ask from another thread. The temporary implementation
        // has no captures and reads no mutable Swift state.
        let style: @convention(c) (AnyClass, Selector) -> Int = { _, _ in NSScroller.Style.overlay.rawValue }
        let replacement = unsafeBitCast(style, to: IMP.self)
        let previous = method_setImplementation(method, replacement)
        let changed = NSScroller.preferredScrollerStyleDidChangeNotification
        override = AnyCancellable {
            // Leave a subsequent implementation installed by AppKit alone.
            guard unsafeBitCast(method_getImplementation(method), to: UInt.self)
                    == unsafeBitCast(replacement, to: UInt.self) else { return }
            method_setImplementation(method, previous)
            NotificationCenter.default.post(name: changed, object: nil)
        }
        // WebKit forwards this change to existing page processes.
        NotificationCenter.default.post(name: changed, object: nil)
    }
}
