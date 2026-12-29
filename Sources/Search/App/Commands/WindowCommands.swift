import AppKit
import Combine

/// SwiftUI owns the reference and fills it once the host mounts. Retaining
/// the window itself here would keep its entire view tree alive.
@MainActor
final class WindowMount {
    weak var window: NSWindow?
    let lightsMoved = PassthroughSubject<Void, Never>()
}

/// One input subscription per application. A mount can outlive a profile
/// switch. Only the view still in the browser's window may take its keys.
@MainActor
final class WindowCommands {
    private struct Listener {
        weak var browser: Browser?
        let mount: WindowMount
    }

    private weak var windows: Browsers?
    private let input: WindowInput?
    private var subscription: AnyCancellable?
    private var listeners: [ObjectIdentifier: Listener] = [:]
    /// WebKit can send an unused shortcut back through the application.
    private var passed: NSEvent?

    init(windows: Browsers, input: WindowInput?) {
        self.windows = windows
        self.input = input
    }

    func watch(_ browser: Browser, in mount: WindowMount) {
        guard browser.windows === windows else { return }
        listeners[ObjectIdentifier(browser)] = Listener(browser: browser, mount: mount)
        guard let input, subscription == nil else { return }
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        subscription = input.publisher(matching: mask).sink { [weak self] event in
            guard let keys = self?.target(for: event.value) else { return }
            if keys.receive(event.value) == nil { event.consume() }
        }
    }

    func forget(_ browser: Browser) {
        listeners[ObjectIdentifier(browser)] = nil
        guard listeners.isEmpty else { return }
        passed = nil
        subscription = nil
    }

    /// Resolve the browser for this delivery. A listener never retains a
    /// view, its browser, or a closure capturing either of them.
    func keys(for browser: Browser) -> WindowKeys? {
        guard let listener = listeners[ObjectIdentifier(browser)], listener.browser === browser else { return nil }
        return WindowKeys(browser: browser, mount: listener.mount)
    }

    func offerToPage(_ event: NSEvent) -> Bool {
        if let passed, PageView.same(passed, event) {
            self.passed = nil
            return false
        }
        passed = event
        return true
    }

    func target(for event: NSEvent) -> WindowKeys? {
        guard let windows else { return nil }
        let key = event.type == .keyDown || event.type == .flagsChanged
        if key, event.window is LauncherPanel { return nil }
        if let window = event.window, let owner = windows.browser(for: window) {
            if key, owner.isPopup {
                // A popup has no listener of its own. The front regular
                // window handles Escape and ⌘W on its behalf (#1146).
                if let front = keys(for: windows.frontBrowser) { return front }
                for browser in windows.all {
                    if let handler = keys(for: browser) { return handler }
                }
                return nil
            }
            guard let keys = keys(for: owner), keys.ownWindow === window else { return nil }
            return keys
        }
        // Panels use the front window for commands. A click belongs to
        // its own view, even during the interval before registration.
        if key { return keys(for: windows.acting) }
        guard let window = event.window else { return nil }
        for listener in listeners.values where listener.mount.window === window {
            if let browser = listener.browser, window === browser.window { return keys(for: browser) }
        }
        return nil
    }
}
