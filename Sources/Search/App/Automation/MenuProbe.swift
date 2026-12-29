import SwiftUI

/// A hidden window has no current mouse event. Limit the synthetic
/// right-click and its clipboard sample to one synchronous menu lookup.
/// Neither a different window nor a later click should see the sample.
@MainActor
final class MenuProbe {
    private var current: (browser: Browser, text: String)?

    func inspect<T>(_ browser: Browser, pasting text: String, _ read: () -> T) -> T {
        let previous = current
        current = (browser, text)
        defer { current = previous }
        return read()
    }

    func rightClick(in window: NSWindow?) -> Bool {
        guard let window else { return false }
        return current?.browser.window === window
    }

    func paste(for browser: Browser) -> String? {
        current?.browser === browser ? current?.text : nil
    }
}

private struct MenuProbeKey: EnvironmentKey {
    static let defaultValue: MenuProbe? = nil
}

extension EnvironmentValues {
    var menuProbe: MenuProbe? {
        get { self[MenuProbeKey.self] }
        set { self[MenuProbeKey.self] = newValue }
    }
}
