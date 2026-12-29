import AppKit
import XCTest
@testable import Search

@MainActor
extension XCTestCase {
    /// A drawing or gesture test has real windows and controls. Only the
    /// application domain and persistence are private to this test case.
    func isolatedWindows() -> Browsers {
        let domain = "windows-\(UUID())"
        let store = UserDefaults(suiteName: domain)!
        var app = AppDependencies.live
        app.preferences = Preferences(store: store, environment: .isolated)
        app.launch = .init { _ in }
        app.exports = FileExports()
        app.imports = FileImports()
        var records = [WindowRecord]()
        var sessions = [UUID: Session.Shape]()
        let journal = WindowRecords(read: { records }, write: { value, _ in records = value })
        let files = SessionRows(readIfPresent: { sessions[$0] }, write: { id, row, _ in sessions[id] = row })
        let registry = Browsers(pins: .isolated, records: journal, sessions: files) { app }
        addTeardownBlock { @MainActor in
            // A release outside a strip can make its own child window.
            for browser in registry.all.reversed() { registry.discard(browser) }
            store.removePersistentDomain(forName: domain)
        }
        return registry
    }

    /// A test of a process-wide adapter needs the real window list.
    /// Closing only its tabs would leave the browser in that list.
    func registerForTest(_ browser: Browser) {
        let registry = browser.windows
        registry.register(browser)
        addTeardownBlock { @MainActor in
            if registry.all.contains(where: { $0 === browser }) { registry.discard(browser) }
        }
    }

    /// A previous agent test can have ordered out the existing room.
    func showPageRoom() -> NSWindow {
        let room = PageRoom.shared.made()
        if !room.isVisible { room.orderBack(nil) }
        addTeardownBlock { @MainActor in room.orderOut(nil) }
        return room
    }
}
