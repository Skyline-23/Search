import AppKit
import Combine

/// One hidden probe watches for unexpected windows while it listens.
/// Another listener in the same process has its own observations and report.
@MainActor
final class BenchScreens {
    /// Set once `pages on` has shown a hidden probe again, so WebKit paints
    /// its pages: from then on the app is no longer hidden, and a window
    /// ordered in would come onto the screen.
    var pagesShown = false
    /// Windows a test run let onto a screen. Every answer names them from
    /// then on, and ./bench fails: a test must never show a window there.
    private(set) var caught: [String] = []
    private var watching = Set<AnyCancellable>()
    var isWatching: Bool { !watching.isEmpty }

    /// A window about to be ordered in during a test run with pages shown
    /// (Windows.open, Windows.show): the app hidden again first, so it
    /// waits unseen. Moving it off the screen isn't enough — AppKit pulls a
    /// titled window back onto one as it comes in. `pages on` again puts
    /// every window away before it shows the app.
    func keepOff() {
        guard Store.testing, pagesShown else { return }
        NSApp.hide(nil)
        pagesShown = false
    }

    /// Any other window that comes onto a screen in a test run — a sheet, a
    /// panel, one made by a path nobody thought of: taken off at once and
    /// named in every answer.
    func start() {
        guard watching.isEmpty else { return }
        // AppKit posts these on the main thread. Hide synchronously,
        // before the next turn can order the test window in.
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didUnhideNotification] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] note in
                    guard let self else { return }
                    if note.name == NSApplication.didUnhideNotification, pagesShown { return }
                    caught.append("the app \(note.name == NSApplication.didUnhideNotification ? "shown" : "brought forward")")
                    NSApp.hide(nil)
                    pagesShown = false
                }
                .store(in: &watching)
        }
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
            .sink { [weak self] note in
                guard let self, let window = note.object as? NSWindow, window.isVisible,
                      window.occlusionState.contains(.visible), Bench.onScreen(window) else { return }
                caught.append("\(type(of: window)) “\(window.title)” at \(NSStringFromRect(window.frame))")
                NSApp.hide(nil)
                pagesShown = false
            }
            .store(in: &watching)
    }

    /// Stopping a short-lived listener must retire its observations.
    func stop() {
        watching.removeAll()
        pagesShown = false
    }
}
