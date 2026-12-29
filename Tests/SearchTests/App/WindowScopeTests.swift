import Combine
import AppKit
import XCTest
@testable import Search

@MainActor
final class WindowScopeTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() { _ = NSApplication.shared }

    func testBookmarksFollowTheFrontWindowInTheirApplication() {
        let first = isolatedWindows(), second = isolatedWindows()
        let one = first.makeWindow(record: WindowRecord())
        let two = first.makeWindow(record: WindowRecord())
        let other = second.makeWindow(record: WindowRecord())
        first.register(one)
        first.register(two)
        second.register(other)
        let menu = first.bookmarkMenu
        XCTAssertTrue(menu.shown === one)
        first.focus.set(two)
        XCTAssertTrue(menu.shown === two)
        XCTAssertTrue(second.bookmarkMenu.shown === other)
        XCTAssertFalse(second.bookmarkMenu === menu)
    }

    func testReplacingARowKeepsTheNewestLiveHoverSubscription() throws {
        let first = isolatedWindows().automation.bench
        let second = isolatedWindows().automation.bench
        let id = UUID()
        let old = try XCTUnwrap(first.hoverRows.events(for: id))
        let new = try XCTUnwrap(first.hoverRows.events(for: id))
        var events = [String]()
        let oldRow = old.sink { _ in events.append("old") }
        let newRow = new.sink { _ in events.append("new") }
        XCTAssertNil(second.hoverRows[id])
        XCTAssertNil(first.hoverPills[id])
        first.hoverRows[id]?.send(true)
        newRow.cancel()
        first.hoverRows[id]?.send(false)
        XCTAssertEqual(events, ["new", "old"])
        oldRow.cancel()
        XCTAssertNil(first.hoverRows[id])
    }

    func testAgentListenerAndTrustArePrivateToTheApplication() throws {
        let first = isolatedWindows(), second = isolatedWindows()
        let a = first.automation.agents, b = second.automation.agents
        let firstPath = first.application.agentAccess.socket.path
        let secondPath = second.application.agentAccess.socket.path
        XCTAssertNotEqual(firstPath, secondPath)
        XCTAssertTrue(a.trust.rememberSimulated(client: "Demo", requirement: "demo"))
        XCTAssertTrue(b.trust.remembered.isEmpty)
        a.start()
        b.start()
        defer { a.stop(); b.stop() }
        XCTAssertTrue(a.running)
        XCTAssertTrue(b.running)
        a.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondPath))
        XCTAssertTrue(b.running)
    }

    func testAgentMarksAndControlsFollowOnlyTheirOwnApplication() throws {
        let first = isolatedWindows(), second = isolatedWindows()
        let one = first.makeWindow(record: WindowRecord())
        let two = first.makeWindow(record: WindowRecord())
        let other = second.makeWindow(record: WindowRecord())
        first.register(one)
        let control = one.automation.agents
        let separate = other.automation.agents
        defer {
            control.showForTest(nil)
            first.discard(one); two.closeAll(); other.closeAll()
        }
        XCTAssertTrue(two.automation.agents === control)
        XCTAssertFalse(separate === control)
        control.showForTest("Test", in: one)
        let session = try XCTUnwrap(control.shown(in: one).first)
        XCTAssertTrue(control.shown(in: two).isEmpty)
        XCTAssertTrue(separate.shown(in: one).isEmpty)
        separate.stopSession(session)
        XCTAssertTrue(control.shown(in: one).first === session)
        let tab = try XCTUnwrap(one.tabs.last)
        tab.agentWorking = true
        XCTAssertEqual(control.state["marked"] as? [String], [Bench.short(tab)])
        XCTAssertEqual(separate.state["marked"] as? [String], [])
    }

    func testChildWindowsInheritProvidersAndDefaultsWithoutSharingInputOrOffers() throws {
        let suite = "windows-\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let signIn = AppDependencies.live.signIn()
        var starts = 0
        var configuration = AppDependencies.live
        configuration.preferences = Preferences(store: store, environment: .isolated)
        configuration.signIn = { signIn }
        configuration.launch = .init()
        let opening = configuration.launch.first.sink { _ in starts += 1 }
        defer { opening.cancel() }
        let windows = Browsers.isolated(application: configuration)
        let parent = windows.makeWindow(record: WindowRecord())
        let popup = parent.windows.makeWindow(record: WindowRecord(space: parent.spaceID), websitePopup: true)
        let other = parent.windows.makeWindow(record: WindowRecord(space: parent.spaceID), privateWindow: true)
        defer { parent.closeAll(); popup.closeAll(); other.closeAll() }

        XCTAssertEqual(starts, 1)
        XCTAssertTrue(popup.websitePopup)
        XCTAssertTrue(other.privateWindow)
        for child in [popup, other] {
            XCTAssertTrue(child.windows === windows)
            XCTAssertTrue(child.signIn.apple === signIn.apple)
            XCTAssertTrue(child.credentials.appleOffer.store === store)
            XCTAssertFalse(child.credentials === parent.credentials)
            XCTAssertFalse(child.typing === parent.typing)
            XCTAssertFalse(child.findSession === parent.findSession)
            XCTAssertFalse(child.prompts === parent.prompts)
        }
        parent.typing.typed = "only here"
        XCTAssertTrue(popup.typing.typed.isEmpty)
        XCTAssertTrue(other.typing.typed.isEmpty)
    }

    func testAutomationRejectsAWindowFromAnotherRegistry() {
        let first = isolatedWindows(), second = isolatedWindows()
        let one = first.makeWindow(record: WindowRecord())
        let two = first.makeWindow(record: WindowRecord())
        let other = second.makeWindow(record: WindowRecord())
        defer { one.closeAll(); two.closeAll(); other.closeAll() }
        XCTAssertTrue(one.automation.bench === two.automation.bench)
        XCTAssertFalse(one.automation.bench === other.automation.bench)
        one.automation.bench.start(for: other)
        XCTAssertFalse(one.automation.bench.running)
    }

    func testTwoRegistriesDoNotShareTheFrontWindowOrTheListOfOwners() {
        var configuration = AppDependencies.live
        configuration.launch = .init()
        let one = Browsers.isolated(application: configuration)
        let two = Browsers.isolated(application: configuration)
        let first = one.makeWindow(record: WindowRecord(), websitePopup: true)
        let second = two.makeWindow(record: WindowRecord(), websitePopup: true)
        one.register(first)
        two.register(second)
        XCTAssertEqual(one.all.count, 1)
        XCTAssertEqual(two.all.count, 1)
        XCTAssertTrue(one.front === first)
        XCTAssertTrue(two.front === second)
        one.discard(first)
        XCTAssertTrue(one.all.isEmpty)
        XCTAssertNil(one.front)
        XCTAssertTrue(two.front === second)
        two.discard(second)
        XCTAssertTrue(two.all.isEmpty)
    }

    func testFirstWindowReadsTheJournalOnlyOnceAndNewWindowsDoNotReadIt() {
        var reads = 0
        var opening = WindowRecord()
        opening.folded = true
        opening.pinless = true
        let journal = WindowRecords(read: {
            reads += 1
            return [opening]
        }, write: { _, _ in })
        var configuration = AppDependencies.live
        configuration.launch = .init()
        let windows = Browsers.isolated(records: journal, application: configuration)
        let first = windows.makeWindow(record: nil)
        defer { first.closeAll() }
        XCTAssertTrue(first.folded)
        XCTAssertTrue(first.pinless)
        XCTAssertEqual(reads, 1)
        let another = windows.makeWindow(record: WindowRecord())
        defer { another.closeAll() }
        XCTAssertFalse(another.pinless)
        XCTAssertEqual(reads, 1)
    }

    func testAnInjectedWindowCannotRestoreAnotherRegistrysTabs() throws {
        var app = AppDependencies.live
        app.launch = .init()
        let left = Browsers.isolated(application: app)
        let right = Browsers.isolated(application: app)
        let one = left.makeWindow(record: WindowRecord())
        defer { one.closeAll() }
        let site = try XCTUnwrap(URL(string: "https://first.example/"))
        one.newTab().restore(url: site, title: "First")
        one.writeSession(now: true)
        XCTAssertEqual(left.sessions.read(one.spaceID).tabs.map(\.url), [site.absoluteString])

        let two = right.makeWindow(record: WindowRecord(space: one.spaceID))
        defer { two.closeAll() }
        XCTAssertFalse(two.canBookmarkAllTabs)
        XCTAssertTrue(right.sessions.read(one.spaceID).tabs.isEmpty)
        XCTAssertEqual(left.sessions.read(one.spaceID).tabs.map(\.url), [site.absoluteString])
    }

    func testClosingTheFileOwnerHandsItsFilesToTheSurvivingWindow() throws {
        let suite = "handoff-\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var files: [UUID: Session.Shape] = [:]
        var journal: [WindowRecord] = []
        let records = WindowRecords(read: { journal }, write: { records, _ in journal = records })
        let rows = SessionRows(readIfPresent: { files[$0] },
                               write: { id, row, _ in files[id] = row })
        var app = AppDependencies.live
        app.launch = .init()
        app.preferences = Preferences(store: store, environment: .isolated)
        let windows = Browsers(pins: .isolated, records: records, sessions: rows, application: app)
        let first = windows.makeWindow(record: WindowRecord())
        windows.register(first)
        let other = windows.makeWindow(record: WindowRecord(space: first.spaceID))
        windows.register(other)
        defer { for browser in windows.all { windows.discard(browser) } }
        XCTAssertTrue(first.usesFiles)
        XCTAssertFalse(other.usesFiles)
        let space = first.spaceID
        let a = try XCTUnwrap(first.tabs.first)
        let b = try XCTUnwrap(other.tabs.first)
        a.restore(url: URL(string: "https://first.example/")!, title: "First")
        b.restore(url: URL(string: "https://second.example/")!, title: "Second")
        first.writeSession(now: true)
        other.writeSession(now: true)
        XCTAssertEqual(files[space]?.tabs.map(\.url), ["https://first.example/"])
        XCTAssertEqual(journal.last?.rows[space.uuidString]?.tabs.map(\.url), ["https://second.example/"])

        windows.discard(first)
        XCTAssertTrue(other.usesFiles)
        XCTAssertTrue(other.record.rows.isEmpty)
        XCTAssertEqual(journal.map(\.id), [other.record.id])
        XCTAssertEqual(files[space]?.tabs.map(\.url), ["https://second.example/"])
    }

    func testFreshLaunchUsesInjectedFilesBeforeConstructingWindows() throws {
        let suite = "fresh-\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set(true, forKey: "tabs.mirror")
        let space = Space(id: UUID(), name: "Fresh", colour: 1, profile: Profile.personalID)
        let twin = UUID()
        let loose = Session.Entry(url: "https://loose.test", title: "", twinID: twin)
        let named = Session.Entry(url: "https://kept.test", title: "", name: "Kept")
        var file = Session.Shape(tabs: [loose, named], active: 1)
        let rows = SessionRows(readIfPresent: { $0 == space.id ? file : nil }, write: { id, value, now in
            XCTAssertTrue(now)
            XCTAssertEqual(space.id, id)
            file = value
        })
        let first = WindowRecord(space: space.id)
        var sibling = WindowRecord(space: space.id)
        var copy = loose
        copy.name = "Same tab, named in the second window"
        sibling.rows[space.id.uuidString] = Session.Shape(tabs: [copy], active: 0)
        var journal = [first, sibling]
        let records = WindowRecords(read: { journal }, write: { value, now in
            XCTAssertTrue(now)
            journal = value
        })
        struct UnexpectedStart: ApplicationSource {
            func makeDependencies() -> AppDependencies {
                XCTFail("A fresh launch must finish before services and windows start")
                return .live
            }
        }
        let windows = Browsers(pins: .isolated, records: records, sessions: rows, application: UnexpectedStart())
        windows.startFresh(spaces: [space], settings: store)
        XCTAssertEqual(file.tabs.map(\.url), [named.url])
        XCTAssertEqual(file.active, -1)
        XCTAssertEqual(journal.map(\.id), [first.id])
    }
}
