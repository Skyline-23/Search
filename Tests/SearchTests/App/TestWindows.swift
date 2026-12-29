import AppKit
import XCTest
@testable import Search

extension Browsers {
    /// Giving a window a private pin library must not leave its rows backed
    /// by the process-wide session files. Each call owns both stores.
    static func isolated(records: WindowRecords? = nil, input: WindowInput? = nil,
                         application: @escaping @MainActor () -> AppDependencies) -> Browsers {
        var saved = [WindowRecord]()
        var sessions = [UUID: Session.Shape]()
        let journal = records ?? WindowRecords(read: { saved }, write: { value, _ in saved = value })
        let files = SessionRows(readIfPresent: { sessions[$0] }, write: { id, row, _ in sessions[id] = row })
        return Browsers(pins: .isolated, records: journal, sessions: files, input: input, application: application)
    }
}

@MainActor
extension XCTestCase {
    /// A drawing or gesture test has real windows and controls. Only the
    /// application domain and persistence are private to this test case.
    func isolatedWindows(input: WindowInput? = nil, configure: (inout AppDependencies) -> Void = { _ in }) -> Browsers {
        let domain = "windows-\(UUID())"
        let store = UserDefaults(suiteName: domain)!
        var app = AppDependencies.live
        app.preferences = Preferences(store: store, environment: .isolated)
        app.launch = .init { _ in }
        app.exports = FileExports()
        app.imports = FileImports()
        app.importRecords = ImportRecords(store: store)
        configure(&app)
        let registry = Browsers.isolated(input: input) { app }
        addTeardownBlock { @MainActor in
            // A release outside a strip can make its own child window.
            for browser in registry.all.reversed() { registry.discard(browser) }
            store.removePersistentDomain(forName: domain)
        }
        return registry
    }

    /// A real window and two real stores without using Personal's
    /// bookmarks.json, import provenance, or history.
    func libraryWindow() -> Browser {
        _ = NSApplication.shared
        let windows = isolatedWindows { app in
            let history = History(file: "history-\(UUID()).json", read: { _ in nil })
            let list = Bookmarks(file: "bookmarks-\(UUID()).json", settings: app.defaults, changes: NotificationCenter())
            app.profile = { _, _ in
                ProfileDependencies(id: Profile.personalID, profiles: .shared, bookmarks: list,
                                    spaces: { [] }, mainHistory: { history }, histories: { [history] },
                                    history: { _ in history }, owner: { _ in nil })
            }
            addTeardownBlock { @MainActor in
                list.retire()
                history.retire()
            }
        }
        let browser = windows.makeWindow(record: WindowRecord())
        windows.register(browser)
        return browser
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
