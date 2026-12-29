import AppKit
import XCTest
@testable import Search

extension Browsers {
    /// Giving a window a private pin library must not leave its rows backed
    /// by the process-wide session files. Each call owns both stores.
    static func isolated(records: WindowRecords? = nil, input: WindowInput? = nil,
                         application: AppDependencies) -> Browsers {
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
        app.launch = .init()
        let agentFolder = FileManager.default.temporaryDirectory.appendingPathComponent("sa-\(UUID().uuidString.prefix(12))")
        app.agentAccess = AgentAccess(folder: agentFolder, vault: MemoryVault())
        app.web.trust = TrustAnswers()
        app.web.certificates = ClientCertificates(source: KeychainCertificates())
        app.exports = FileExports()
        app.imports = FileImports()
        app.importRecords = ImportRecords(store: store)
        configure(&app)
        let registry = Browsers.isolated(input: input, application: app)
        addTeardownBlock { @MainActor in
            // A release outside a strip can make its own child window.
            for browser in registry.all.reversed() { registry.discard(browser) }
            registry.automation.agents.stop()
            try? FileManager.default.removeItem(at: agentFolder)
            store.removePersistentDomain(forName: domain)
        }
        return registry
    }

    /// A real window and two real stores without using Personal's
    /// bookmarks.json, import provenance, or history.
    func libraryWindow() -> Browser {
        _ = NSApplication.shared
        let windows = isolatedWindows { app in
            let fixture = ProfileFixture([.first()])
            fixture.settings = app.defaults
            app.directory = fixture.make()
            let history = app.directory.history(for: Space.firstID)
            let list = app.directory.libraries.bookmarks(Profile.personalID)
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

    /// AppKit's event queue belongs to the test process. Sending directly
    /// to a window leaves the last queued mouse-up as the current event,
    /// which can end SwiftUI's next drag before it reaches a drop target.
    /// Post to this offscreen window only, without moving the real mouse.
    func dispatchMouseEvent(_ event: NSEvent, in window: NSWindow) {
        NSApp.postEvent(event, atStart: false)
        // Earlier windows can leave dozens of events behind. Stop after
        // our event rather than after any particular number of them.
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            guard let queued = NSApp.nextEvent(matching: .any, until: deadline,
                                               inMode: .default, dequeue: true) else { break }
            NSApp.sendEvent(queued)
            if queued.type == event.type, queued.window === window { return }
        }
        XCTFail("Mouse event did not reach its test window")
    }

    /// Offscreen pages start a second late (#1074). Do not let the loading
    /// ring change the view under a drag that is meant to test another event.
    func waitForDragSource(_ tab: Search.Tab) async throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, tab.built?.url == nil || tab.loading || tab.built?.isLoading == true {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(tab.built?.url)
        XCTAssertFalse(tab.loading || tab.built?.isLoading == true)
    }

    /// A previous agent test can have ordered out the existing room.
    func showPageRoom() -> NSWindow {
        let room = PageRoom.shared.made()
        if !room.isVisible { room.orderBack(nil) }
        addTeardownBlock { @MainActor in room.orderOut(nil) }
        return room
    }
}
