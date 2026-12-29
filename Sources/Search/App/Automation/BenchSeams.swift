import AppKit
import ObjectiveC

/// The bench's `seam`, test runs only: a hidden probe's browser window told
/// it is in full screen, in or out of sight, or minimised, without AppKit
/// moving it or showing it. A hidden window never enters full screen and is never in
/// view, so the code that asks (the key monitor's Escape, idea 582; the
/// floating video waiting for the window to be out of sight, idea 470) is
/// reached only this way. The window's own class answers `styleMask` and
/// `occlusionState` as told, for that one window, and counts what reaches
/// it; every other window, and that one once let go, is answered as before.
/// (A subclass swapped in for the window's own broke SwiftUI's KVO on it.)
@MainActor
final class BenchSeams {
    /// Full screen as told, or AppKit's own (nil).
    var fullScreen: Bool?
    /// In sight as told, or AppKit's own (nil).
    var visible: Bool?
    /// Minimised as told, or AppKit's own (nil): a hidden window can't be
    /// put in the Dock without showing the app.
    var minimized: Bool?
    /// Escape presses that went on to the window itself (sendEvent), where
    /// AppKit would take a window out of full screen on one.
    var escapes = 0
    /// Asks to leave or enter full screen, kept from AppKit while faked.
    var toggles = 0
    private static var key: UnsafeMutableRawPointer {
        Unmanaged.passUnretained(BenchSeams.self as AnyObject).toOpaque()
    }

    static func current(_ window: NSWindow) -> BenchSeams? {
        objc_getAssociatedObject(window, key) as? BenchSeams
    }

    static func fake(_ window: NSWindow) -> BenchSeams {
        if let attached = current(window) { return attached }
        let state = BenchSeams()
        objc_setAssociatedObject(window, key, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        guard var cls: AnyClass = object_getClass(window) else { return state }
        // Keep SwiftUI's observing subclass in front of the window.
        if String(cString: class_getName(cls)).hasPrefix("NSKVONotifying_"), let own = class_getSuperclass(cls) { cls = own }
        // Only the fact that the methods are installed belongs to the
        // class. No window reference or simulated value lives there.
        if objc_getAssociatedObject(cls, key) == nil {
            install(on: cls)
            objc_setAssociatedObject(cls, key, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        return state
    }

    static func restore(_ window: NSWindow) {
        objc_setAssociatedObject(window, key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// A native getter can also run off the main thread. Only use the
    /// test answer on AppKit's thread and pass other reads through.
    private nonisolated static func probe<T: Sendable>(_ object: AnyObject,
                                                       _ read: @MainActor (BenchSeams) -> T?) -> T? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated {
            guard let window = object as? NSWindow, let state = current(window) else { return nil }
            return read(state)
        }
    }

    private nonisolated static func install(on cls: AnyClass) {
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
        typealias Send = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        /// The class's own method put in place of what it had, or inherited.
        func override(_ sel: Selector, _ types: String, _ make: (IMP) -> Any) {
            guard let method = class_getInstanceMethod(cls, sel) else { return }
            let old = method_getImplementation(method)
            let imp = imp_implementationWithBlock(make(old))
            if !class_addMethod(cls, sel, imp, types) { method_setImplementation(method, imp) }
        }
        override(#selector(getter: NSWindow.styleMask), "Q@:") { old in
            { (me: AnyObject) -> UInt in
                var mask = NSWindow.StyleMask(rawValue: unsafeBitCast(old, to: Getter.self)(me, #selector(getter: NSWindow.styleMask)))
                if let on = probe(me, { $0.fullScreen }) {
                    if on { mask.insert(.fullScreen) } else { mask.remove(.fullScreen) }
                }
                return mask.rawValue
            } as @convention(block) (AnyObject) -> UInt
        }
        override(#selector(getter: NSWindow.occlusionState), "Q@:") { old in
            { (me: AnyObject) -> UInt in
                var state = NSWindow.OcclusionState(rawValue: unsafeBitCast(old, to: Getter.self)(me, #selector(getter: NSWindow.occlusionState)))
                if let on = probe(me, { $0.visible }) {
                    if on { state.insert(.visible) } else { state.remove(.visible) }
                }
                return state.rawValue
            } as @convention(block) (AnyObject) -> UInt
        }
        typealias Flag = @convention(c) (AnyObject, Selector) -> Bool
        override(#selector(getter: NSWindow.isMiniaturized), "B@:") { old in
            { (me: AnyObject) -> Bool in
                if let on = probe(me, { $0.minimized }) { return on }
                return unsafeBitCast(old, to: Flag.self)(me, #selector(getter: NSWindow.isMiniaturized))
            } as @convention(block) (AnyObject) -> Bool
        }
        // Out of the Dock as told: a hidden window can't really come out of
        // it, so the one that was told it is minimised stops saying so.
        override(#selector(NSWindow.deminiaturize(_:)), "v@:@") { old in
            { (me: AnyObject, sender: AnyObject?) in
                if probe(me, { state in
                    guard state.minimized != nil else { return false }
                    state.minimized = false
                    return true
                }) == true { return }
                unsafeBitCast(old, to: Send.self)(me, #selector(NSWindow.deminiaturize(_:)), sender)
            } as @convention(block) (AnyObject, AnyObject?) -> Void
        }
        override(#selector(NSWindow.sendEvent(_:)), "v@:@") { old in
            { (me: AnyObject, event: NSEvent) in
                let _: Void? = probe(me) { state in
                    if event.type == .keyDown, event.keyCode == 53 { state.escapes += 1 }
                    return ()
                }
                unsafeBitCast(old, to: Send.self)(me, #selector(NSWindow.sendEvent(_:)), event)
            } as @convention(block) (AnyObject, NSEvent) -> Void
        }
        // Never a real full screen from a probe told it is in one: it would
        // show the window.
        override(#selector(NSWindow.toggleFullScreen(_:)), "v@:@") { old in
            { (me: AnyObject, sender: AnyObject?) in
                if probe(me, { state in
                    guard state.fullScreen != nil else { return false }
                    state.toggles += 1
                    return true
                }) == true { return }
                unsafeBitCast(old, to: Send.self)(me, #selector(NSWindow.toggleFullScreen(_:)), sender)
            } as @convention(block) (AnyObject, AnyObject?) -> Void
        }
    }
}
