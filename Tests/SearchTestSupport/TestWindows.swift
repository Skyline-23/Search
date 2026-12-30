import AppKit
import WebKit
import XCTest
@testable import Search

@MainActor
final class TestSessionRows: SessionRows {
    var files = [UUID: Session.Shape]()
    private(set) var writes = [(space: UUID, immediately: Bool)]()
    private(set) var removals = [(space: UUID, reason: Backups.Going)]()

    func readIfPresent(_ space: UUID) -> Session.Shape? { files[space] }

    func write(_ space: UUID, _ value: Session.Shape, _ immediately: Bool) {
        files[space] = value
        writes.append((space, immediately))
    }

    func erase(_ space: UUID, _ reason: Backups.Going) {
        files[space] = nil
        removals.append((space, reason))
    }
}

@MainActor
final class TestWindowRecords: WindowRecords {
    private(set) var saved: [WindowRecord]
    private(set) var reads = 0
    private(set) var deferred = false

    init(_ records: [WindowRecord] = []) { saved = records }

    func read() -> [WindowRecord] {
        reads += 1
        return saved
    }

    func write(_ records: [WindowRecord], _ now: Bool) {
        saved = records
        if !now { deferred = true }
    }
}

struct OfflineFeeds: FeedLoading {
    func load(_ url: URL) async -> Result<Feed.Read, Feed.Problem> { .failure(.network) }
}

extension Browsers {
    /// Giving a window a private pin library must not leave its rows backed
    /// by the process-wide session files. Each call owns both stores.
    static func isolated(records: (any WindowRecords)? = nil, input: WindowInput? = nil,
                         application: AppDependencies, pins: PinLibrary? = nil) -> Browsers {
        let journal = records ?? TestWindowRecords()
        let files = TestSessionRows()
        return Browsers(pins: pins ?? .isolated, feeds: OfflineFeeds(), records: journal, sessions: files,
                        performance: PerfLog(enabled: false), draws: ViewDraws(enabled: true), input: input, application: application)
    }
}

@MainActor
extension XCTestCase {
    func isolatedWindows(input: WindowInput? = nil, records: (any WindowRecords)? = nil, folder: URL? = nil,
                         profiles: TestProfiles = .memory, pins: PinLibrary? = nil,
                         packagePreferences: any PackagePreferences = TestPackagePreferences(),
                         configure: (inout AppDependencies) -> Void = { _ in }) -> Browsers {
        let deletion = TestProfileDeletion()
        if case .files = profiles { deletion.includeBackups = true }
        var app = isolatedApplication(in: folder, deletion: deletion, profiles: profiles,
                                      packagePreferences: packagePreferences)
        configure(&app)
        let registry = Browsers.isolated(records: records, input: input, application: app, pins: pins)
        deletion.windows = registry
        addTeardownBlock { @MainActor in
            // A release outside a strip can make its own child window.
            for browser in registry.all.reversed() { registry.discard(browser) }
            registry.automation.agents.stop()
        }
        return registry
    }

    /// A real window and two real stores without using Personal's
    /// bookmarks.json, import provenance, or history.
    func libraryWindow() -> Browser {
        _ = NSApplication.shared
        let windows = isolatedWindows()
        let browser = windows.makeWindow(record: WindowRecord())
        windows.register(browser)
        return browser
    }

    func appleWindow(link: AppleLink) -> Browser {
        let windows = isolatedWindows { app in
            let apple = ApplePasswords(helper: TestAppleHelper { link }, policy: app.preferences, entitled: false)
            app.signIn.apple = apple
        }
        return windows.makeWindow(record: WindowRecord())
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
}

/// Share services only between windows created by the same test.
class WindowTestCase: XCTestCase {
    let testFolder = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
    fileprivate var registry: Browsers?

    // XCTest runs teardown blocks *before* tearDown(). A case closing a
    // window there still needs its registry, even after its blocks ran.
    // XCTest can keep the case alive for the rest of the suite.
    final override func invokeTest() {
        defer { registry = nil }
        super.invokeTest()
    }

    /// Only tests sending real AppKit events need process input monitoring.
    @MainActor var testWindowInput: WindowInput? { nil }
    @MainActor var testProfiles: TestProfiles { .memory }
    @MainActor var testPins: PinLibrary { .isolated }
    @MainActor func configure(_ app: inout AppDependencies) {}

    /// Cleanup must not build a fixture. isolatedWindows registers cleanup
    /// blocks, and XCTest has already started draining them in tearDown.
    @MainActor final var existingTestWindows: Browsers? { registry }

    @MainActor final var testWindows: Browsers {
        if let registry { return registry }
        TestWorld.enter()
        let windows = isolatedWindows(input: testWindowInput, folder: testFolder, profiles: testProfiles,
                                      pins: testPins, configure: configure)
        registry = windows
        return windows
    }

    @MainActor final func showPageRoom() -> NSWindow {
        let room = testWindows.automation.room.made()
        if !room.isVisible { room.orderBack(nil) }
        addTeardownBlock { @MainActor in room.orderOut(nil) }
        return room
    }

    /// Simulate a relaunch with a new model reading the same defaults.
    @MainActor final func reloadedPreferences() -> Preferences {
        Preferences(store: testWindows.preferences.store,
                    environment: .isolated(in: testFolder, profiles: testWindows.directory.profiles))
    }
}

/// File format and recovery tests use disk inside TestWorld. The
/// profile files belong to this test for its lifetime.
@MainActor
class ProfileFileTestCase: WindowTestCase {
    override var testProfiles: TestProfiles { .files }

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: testFolder, withIntermediateDirectories: true)
        addTeardownBlock { [testFolder] in try? FileManager.default.removeItem(at: testFolder) }
    }
}

/// Handoff, notifications and downloads all exclude private pages.
/// Use a different normal website store for every test of those paths.
@MainActor
class StoredPageTestCase: WindowTestCase {
    let stores = TestWebsiteStores()
    override var testProfiles: TestProfiles { .pages(stores) }

    override func tearDown() async throws {
        registry = nil
        try await super.tearDown()
        for id in stores.created { try await removeStore(id) }
    }

    private func removeStore(_ id: UUID) async throws {
        // Closing the last view returns before WebKit has retired its
        // network connection. Keep a bound and report any removal error.
        let deadline = ContinuousClock.now + .seconds(3)
        while true {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: id)
                return
            } catch {
                guard .now < deadline else { throw error }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}

extension NSWindow {
    /// AppKit may use a proxy for the editor's delegate. Check which
    /// control actually owns this window's current field editor.
    func addressFieldUses(_ editor: NSTextView) -> Bool {
        func ownsEditor(_ view: NSView) -> Bool {
            if let field = view as? AddressField.Field, field.currentEditor() === editor { return true }
            return view.subviews.contains(where: ownsEditor)
        }
        guard let contentView else { return false }
        return ownsEditor(contentView)
    }
}
