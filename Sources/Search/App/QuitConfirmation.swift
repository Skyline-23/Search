import AppKit

/// The prompt can run without a window. Its nesting guard lives with
/// the application receiving the Quit command.
@MainActor
final class QuitConfirmation {
    private let settings: UserDefaults
    private var askingToQuit = false

    init(settings: UserDefaults) { self.settings = settings }

    /// Only the user's Quit command asks; updater and system termination
    /// still go straight through the existing cleanup below.
    ///
    /// Asks whenever Settings › General › Ask before quitting is on, or while
    /// any download is still running so ⌘Q doesn't silently stop it (#1528,
    /// idea 1154).
    func shouldQuit(activeDownloads: Int) -> Bool {
        guard !askingToQuit else { return false }
        let confirms = settings.bool(forKey: Preferences.confirmQuitKey)
        guard confirms || activeDownloads > 0 else { return true }
        askingToQuit = true
        defer { askingToQuit = false }
        let alert = NSAlert()
        alert.messageText = "Quit Search?"
        if activeDownloads == 1 {
            alert.informativeText = "A download is still in progress. Quitting now will stop it."
        } else if activeDownloads > 1 {
            alert.informativeText = "\(activeDownloads) downloads are still in progress. Quitting now will stop them."
        } else {
            alert.informativeText = "Your windows and tabs will close."
        }
        alert.addButton(withTitle: "Quit").keyEquivalent = ""
        let cancel = alert.addButton(withTitle: "Cancel")
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        // Making Cancel the Return default replaces its Escape equivalent.
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === alert.window, event.keyCode == 53 else { return event }
            cancel.performClick(nil)
            return nil
        }
        defer { if let escape { NSEvent.removeMonitor(escape) } }
        return alert.runModal() == .alertFirstButtonReturn
    }
}
