import AppKit

/// Menus can overlap, and AppKit keeps only a weak reference to a
/// target. Let each item own its command for exactly as long as the
/// item exists, without keeping an old window alive.
@MainActor
protocol BrowserMenuCommand {
    func perform(in browser: Browser)
}

extension BrowserMenuCommand {
    func item(_ title: String, in browser: Browser, key: String = "", checked: Bool = false) -> NSMenuItem {
        let target = BrowserMenuTarget(self, browser: browser)
        let item = NSMenuItem(title: title, action: #selector(BrowserMenuTarget.fire), keyEquivalent: key)
        item.representedObject = target
        item.target = target
        item.keyEquivalentModifierMask = key.isEmpty ? [] : .control
        item.state = checked ? .on : .off
        return item
    }
}

@MainActor
private final class BrowserMenuTarget: NSObject {
    private let command: any BrowserMenuCommand
    private weak var browser: Browser?

    init(_ command: any BrowserMenuCommand, browser: Browser) {
        self.command = command
        self.browser = browser
    }

    @objc func fire() {
        if let browser { command.perform(in: browser) }
    }
}
