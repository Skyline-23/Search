import Combine
import AppKit
import XCTest
import TransientPreferences
@testable import Search

@MainActor
final class WindowScopeTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
    }

    func testOnlyTheOwnersWindowNotificationsCanShutItsLastWindow() {
        let owner = isolatedWindows()
        let other = isolatedWindows()
        let browser = owner.makeWindow(record: WindowRecord())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { browser.window = nil; window.close() }
        owner.register(browser)
        browser.window = window
        owner.watchFrames()
        owner.watchFrames()
        other.watchFrames()
        other.desktop.appEvents.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertFalse(browser.shut)
        owner.desktop.appEvents.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertTrue(browser.shut)
        XCTAssertTrue(other.all.isEmpty)
    }

    func testDisplayObserverCancellationReleasesOnlyItsSampler() async throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            throw XCTSkip("A display link requires a display")
        }
        weak var second: DisplaySampling?
        let active = autoreleasepool {
            let other = DisplaySampling()
            second = other
            return other.start(on: screen, minimum: 60)
        }
        defer { active.cancel() }
        weak var first: DisplaySampling?
        do {
            let sampling = DisplaySampling()
            first = sampling
            let observation = sampling.start(on: screen, minimum: 60)
            observation.cancel()
            observation.cancel()
        }
        for _ in 0..<20 where first != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(first)
        XCTAssertNotNil(second)
    }

    func testTabNameWidthsFollowTheirApplicationAndFontSize() {
        let a = isolatedWindows(), b = isolatedWindows()
        let first = a.makeWindow(record: WindowRecord())
        let second = a.makeWindow(record: WindowRecord())
        let other = b.makeWindow(record: WindowRecord())
        defer { first.closeAll(); second.closeAll(); other.closeAll() }
        let name = "Group"
        let normal = other.tabText.heading(name)
        first.tabText.testShortfall = 6
        XCTAssertEqual(first.tabText.heading(name), normal - 6)
        XCTAssertEqual(second.tabText.heading(name, numbered: true), normal - 6 + 23)
        XCTAssertEqual(other.tabText.heading(name), normal)

        let port = AtRest(kind: .secure, lead: "", name: "example.test", tail: ":8080")
        let plain = AtRest(kind: .notSecure, lead: "", name: port.name, tail: port.tail)
        let width = first.tabText.besideName(port, size: 12)
        XCTAssertGreaterThan(width, 0)
        XCTAssertEqual(first.tabText.besideName(plain, size: 12), width + 14)
        XCTAssertGreaterThan(first.tabText.besideName(port, size: 18), width)
        XCTAssertEqual(second.tabText.besideName(port, size: 12), width)
    }

    func testColumnGeometryCannotOverwriteAnotherWindowsMeasurements() throws {
        let app = isolatedWindows()
        let first = app.makeWindow(record: WindowRecord())
        let second = app.makeWindow(record: WindowRecord())
        defer { first.closeAll(); second.closeAll() }
        let left = try XCTUnwrap(first.columnProbe)
        let right = try XCTUnwrap(second.columnProbe)
        var widths: [CGFloat?] = []
        let own = left.edgeWidths.sink { widths.append($0) }
        let other = right.edgeWidths.sink { _ in XCTFail("A second window must not resize") }
        left.edgeWidths.send(240)
        left.edgeWidths.send(nil)
        XCTAssertEqual(widths, [240, nil])
        withExtendedLifetime((own, other)) {}
        let row = UUID()
        left.liveRows[row] = .zero
        left.window["units"] = 10
        left.address = (.zero, 50)
        right.window["units"] = 20
        XCTAssertTrue(right.liveRows.isEmpty)
        XCTAssertNil(right.address)
        XCTAssertEqual(left.window["units"], 10)
        XCTAssertEqual(right.window["units"], 20)
    }

    func testDrawCountsFollowTheApplicationAndBookmarkFramesFollowTheWindow() throws {
        let left = isolatedWindows(), right = isolatedWindows()
        let first = left.makeWindow(record: WindowRecord())
        let second = left.makeWindow(record: WindowRecord())
        let other = right.makeWindow(record: WindowRecord())
        defer { first.closeAll(); second.closeAll(); other.closeAll() }
        let leftBar = try XCTUnwrap(first.barProbe)
        let rightBar = try XCTUnwrap(second.barProbe)
        let bookmark = UUID()
        leftBar.frames[bookmark] = .zero
        XCTAssertNil(rightBar.frames[bookmark])
        XCTAssertTrue(first.draws === second.draws)
        XCTAssertFalse(first.draws === other.draws)
        first.draws.count("one")
        second.draws.count("two")
        XCTAssertEqual(left.draws.bodies["one"], 1)
        XCTAssertEqual(first.draws.bodies["two"], 1)
        XCTAssertNil(other.draws.bodies["one"])
        let disabled = ViewDraws(enabled: false)
        disabled.count("row")
        XCTAssertTrue(disabled.bodies.isEmpty)
    }

    func testLaunchTimingsAreOptInAndTearDownWithTheirOwner() throws {
        let first = isolatedWindows(), second = isolatedWindows()
        XCTAssertFalse(first.performance === second.performance)
        first.performance.install()
        first.performance.mark("hidden")
        XCTAssertTrue(first.performance.observers.isEmpty)
        XCTAssertTrue(first.performance.marks.isEmpty)

        var active: PerfLog? = PerfLog(enabled: true)
        let other = PerfLog(enabled: true)
        weak var installed: PerfLog?
        installed = active
        active?.install()
        let observers = try XCTUnwrap(active?.observers)
        XCTAssertEqual(observers.count, 2)
        active?.install()
        XCTAssertEqual(active?.observers.map(ObjectIdentifier.init), observers.map(ObjectIdentifier.init))
        XCTAssertTrue(observers.allSatisfy { CFRunLoopObserverIsValid($0) })
        active?.mark("restored")
        let restored = try XCTUnwrap(active?.marks["restored"])
        active?.mark("restored")
        XCTAssertEqual(active?.marks["restored"], restored)
        XCTAssertNil(other.marks["restored"])
        active = nil
        XCTAssertNil(installed)
        XCTAssertTrue(observers.allSatisfy { !CFRunLoopObserverIsValid($0) })
    }

    func testTransientPanelsHaveAnApplicationOwner() {
        let left = isolatedWindows(), right = isolatedWindows()
        let first = left.makeWindow(record: WindowRecord())
        let second = left.makeWindow(record: WindowRecord())
        let separate = right.makeWindow(record: WindowRecord())
        XCTAssertTrue(first.popovers === second.popovers)
        XCTAssertTrue(first.popovers.spaceTip === second.popovers.spaceTip)
        XCTAssertFalse(first.popovers.spaceTip === separate.popovers.spaceTip)
        let id = UUID()
        first.popovers.speakers.hovered.insert(id)
        XCTAssertTrue(second.popovers.speakers.hovered.contains(id))
        XCTAssertFalse(separate.popovers.speakers.hovered.contains(id))
        XCTAssertTrue(first.popovers.pinPreview === second.popovers.pinPreview)
        XCTAssertFalse(first.popovers.pinPreview === separate.popovers.pinPreview)
        first.popovers.folderPeek.testInFront = true
        XCTAssertTrue(second.popovers.folderPeek.testInFront)
        XCTAssertFalse(separate.popovers.folderPeek.testInFront)
        weak var pending: SpaceTip?
        do {
            let tip = SpaceTip(input: nil, motion: first.prefs.motion)
            pending = tip
            tip.hover(true, space: .first(), over: nil, beside: false)
            tip.hover(false, space: .first(), over: nil, beside: false)
        }
        XCTAssertNil(pending)
    }

    func testPointerDecisionsAndReturnedEscapeStayWithTheirApplication() throws {
        _ = NSApplication.shared
        let a = isolatedWindows(), b = isolatedWindows()
        let first = a.makeWindow(record: WindowRecord())
        let second = a.makeWindow(record: WindowRecord())
        let page = PageView(surface: first.pageServices.surface, frame: .zero,
                            configuration: first.pageServices.configuration(shy: true))
        let input = first.pageServices.input
        XCTAssertTrue(input === second.pageServices.input)
        XCTAssertFalse(input === b.pageServices.input)
        var replies = [Bool]()
        first.askedForPointerLock(page) { replies.append($0) }
        XCTAssertEqual(replies, [false])
        XCTAssertEqual(input.pointer.answered, "denied: not a tab")
        XCTAssertEqual(b.pageServices.input.pointer.asked, 0)

        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 1, windowNumber: 0, context: nil, characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        input.escape.handOver(escape)
        XCTAssertFalse(b.pageServices.input.escape.cameBack(escape))
        XCTAssertTrue(second.pageServices.input.escape.cameBack(escape))
        XCTAssertFalse(input.escape.cameBack(escape))
    }

    func testProxyConfigurationAndSessionsStayWithTheOwningApplication() throws {
        let left = isolatedWindows(), right = isolatedWindows()
        let other = right.proxy.sessions.session
        let original = left.proxy.sessions.session
        XCTAssertFalse(original === other)
        XCTAssertTrue(left.proxy === left.pageServices.proxy)
        XCTAssertTrue(right.proxy === right.pageServices.proxy)
        let setting = ProxySettingsValue(mode: .socks5, host: "localhost", port: "1080", username: "test")
        try left.proxy.save(setting, password: "fixture")
        XCTAssertFalse(left.proxy.sessions.session === original)
        XCTAssertEqual(left.proxy.savedPassword, "fixture")
        XCTAssertEqual(right.proxy.savedPassword, "")
        XCTAssertTrue(right.proxy.sessions.session === other)
        XCTAssertNotNil(left.proxy.effective(for: Profile.personalID))
        XCTAssertNil(right.proxy.effective(for: Profile.personalID))
    }

    func testAssistantAccountsNeverShareTheirEndpointKeysOrSignInFlow() throws {
        let first = isolatedWindows().assistance
        let second = isolatedWindows().assistance
        XCTAssertFalse(first.useTestServer(try XCTUnwrap(URL(string: "https://example.org/"))))
        let mock = try XCTUnwrap(URL(string: "http://localhost:8080/"))
        XCTAssertTrue(first.useTestServer(mock))
        XCTAssertFalse(first.account.signIn === second.account.signIn)
        XCTAssertEqual(first.account.keys.save("fixture-1234", for: .openRouter), .kept)
        XCTAssertNil(second.account.keys.hint(for: .openRouter))
        XCTAssertNil(second.account.client.testServer)
        XCTAssertTrue(first.account.client.allowed(mock, for: .openRouter))
        XCTAssertFalse(second.account.client.allowed(mock, for: .openRouter))
        XCTAssertFalse(first.account.client.allowed(AIProvider.openRouter.base, for: .openRouter))
        XCTAssertTrue(second.account.client.allowed(AIProvider.openRouter.base, for: .openRouter))
        XCTAssertTrue(first.useTestServer(mock))
        XCTAssertEqual(first.account.keys.hint(for: .openRouter), "••••1234")
        XCTAssertTrue(first.useTestServer(try XCTUnwrap(URL(string: "http://localhost:8081/"))))
        XCTAssertNil(first.account.keys.hint(for: .openRouter))
    }

    func testAssistantEngineAndModelLocationsBelongToOneApplication() {
        let a = isolatedWindows(), b = isolatedWindows()
        let engine = a.assistance.engine
        XCTAssertTrue(a.assistance.engine === engine)
        XCTAssertFalse(b.assistance.engine === engine)
        let fixture = URL(fileURLWithPath: "/dev/null")
        engine.testEngine = fixture
        engine.testModels = fixture
        engine.offered = AIEngine.Offer(version: 42, url: fixture, sha256: "", size: 10)
        XCTAssertNil(b.assistance.engine.testEngine)
        XCTAssertNil(b.assistance.engine.testModels)
        XCTAssertNil(b.assistance.engine.offered)
    }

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

    func testSecondaryClickSurvivingItsWindowLetsGoOfThePage() async throws {
        let windows = isolatedWindows()
        let catcher = RightClick.Catcher()
        weak var window: Browser?
        weak var page: Tab?
        do {
            let browser = windows.makeWindow(record: WindowRecord())
            windows.open(browser, frame: nil, foreground: false)
            window = browser
            page = try XCTUnwrap(browser.active)
            catcher.target = SecondaryClick(.history(back: true), in: browser, tab: page)
            XCTAssertEqual(catcher.target?.opensTab, false)
            windows.discard(browser)
        }
        for _ in 0..<100 where window != nil || page != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(catcher.target)
        XCTAssertNil(catcher.target?.menu())
        XCTAssertNil(window)
        XCTAssertNil(page)
    }

    func testClosingAWindowReleasesItsTabPill() async throws {
        try await checkHoverLifetime(sidebar: false)
    }

    func testClosingAWindowReleasesItsSidebarRow() async throws {
        try await checkHoverLifetime(sidebar: true)
    }

    func testClosingAWindowReleasesItsIconTile() async throws {
        try await checkHoverLifetime(sidebar: true, icons: true)
    }

    private func checkHoverLifetime(sidebar: Bool, icons: Bool = false) async throws {
        let windows = isolatedWindows()
        windows.preferences.sidebar = sidebar
        windows.preferences.sideIcons = icons
        let bench = windows.automation.bench
        let hovers = sidebar ? bench.hoverRows : bench.hoverPills
        let keep = windows.makeWindow(record: WindowRecord())
        windows.open(keep, frame: nil, foreground: false)
        let other = try XCTUnwrap(keep.active?.id)
        weak var browser: Browser?
        weak var window: NSWindow?
        weak var tab: Tab?
        let id: Tab.ID
        do {
            let closing = windows.makeWindow(record: WindowRecord())
            windows.open(closing, frame: nil, foreground: false)
            browser = closing
            window = closing.window
            tab = closing.active
            id = try XCTUnwrap(tab?.id)
            for _ in 0..<100 where hovers[id] == nil || hovers[other] == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNotNil(hovers[id])
            XCTAssertNotNil(hovers[other])
            windows.discard(closing)
        }
        for _ in 0..<100 where browser != nil || window != nil || tab != nil || hovers[id] != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(window)
        XCTAssertNil(browser)
        XCTAssertNil(tab)
        XCTAssertNil(hovers[id])
        XCTAssertNotNil(hovers[other])
        XCTAssertEqual(windows.all.count, 1)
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
        let one = isolatedApplication(), two = isolatedApplication()
        let first = Browsers.isolated(application: one), second = Browsers.isolated(application: two)
        let a = first.automation.agents, b = second.automation.agents
        let firstPath = one.automation.agents.socket.path
        let secondPath = two.automation.agents.socket.path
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
        let configuration = isolatedApplication()
        let store = configuration.defaults
        let signIn = configuration.signIn.window()
        var starts = 0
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
        let one = isolatedWindows(), two = isolatedWindows()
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

    func testTwoJournalsCanReopenTheSameFileNameIndependently() {
        let first = isolatedLibrary(), second = isolatedLibrary()
        func disk(_ library: TestLibrary) -> DiskWindowRecords {
            DiskWindowRecords(file: library.folder.appendingPathComponent("windows.json"), writer: library.writer)
        }
        let a = WindowRecord(), b = WindowRecord()
        disk(first).write([a], false)
        disk(second).write([b], true)
        first.writer.drain()
        XCTAssertEqual(disk(first).read().map(\.id), [a.id])
        XCTAssertEqual(disk(second).read().map(\.id), [b.id])
    }

    func testFirstWindowReadsTheJournalOnlyOnceAndNewWindowsDoNotReadIt() {
        var opening = WindowRecord()
        opening.folded = true
        opening.pinless = true
        let journal = TestWindowRecords([opening])
        let windows = isolatedWindows(records: journal)
        let first = windows.makeWindow(record: nil)
        defer { first.closeAll() }
        XCTAssertTrue(first.folded)
        XCTAssertTrue(first.pinless)
        XCTAssertEqual(journal.reads, 1)
        let another = windows.makeWindow(record: WindowRecord())
        defer { another.closeAll() }
        XCTAssertFalse(another.pinless)
        XCTAssertEqual(journal.reads, 1)
    }

    func testAnInjectedWindowCannotRestoreAnotherRegistrysTabs() throws {
        let left = isolatedWindows(), right = isolatedWindows()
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

    func testSpaceDeletionErasesOnlyTheOwningSessionAndPreservesItsReason() throws {
        let apps = [isolatedWindows(), isolatedWindows()]
        let work = Space(id: UUID(), name: "Work", colour: 0)
        let shape = Session.Shape(tabs: [Session.Entry(url: "https://example.test/", title: "Page")], active: 0)
        for app in apps {
            app.preferences.usesSpaces = true
            app.directory.replace([.first(), work])
            app.sessions.write(work.id, shape, true)
        }
        for (index, app) in apps.enumerated() {
            let browser = app.makeWindow(record: WindowRecord())
            defer { browser.closeAll() }
            if index == 1 {
                XCTAssertEqual(app.sessions.read(work.id).tabs.map(\.url), ["https://example.test/"])
            }
            browser.deleteSpace(work.id, bySync: index == 1)
            let rows = try XCTUnwrap(app.sessions as? TestSessionRows)
            XCTAssertNil(rows.readIfPresent(work.id))
            XCTAssertEqual(rows.removals.map(\.space), [work.id])
            XCTAssertEqual(rows.removals.first?.reason, index == 1 ? .bySync : .byYou)
        }
    }

    func testClosingTheFileOwnerHandsItsFilesToTheSurvivingWindow() throws {
        let app = isolatedApplication()
        let records = TestWindowRecords()
        let rows = TestSessionRows()
        let windows = Browsers(pins: .isolated, feeds: OfflineFeeds(), records: records, sessions: rows,
                               performance: PerfLog(enabled: false), draws: ViewDraws(enabled: true), application: app)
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
        XCTAssertEqual(rows.files[space]?.tabs.map(\.url), ["https://first.example/"])
        XCTAssertEqual(records.saved.last?.rows[space.uuidString]?.tabs.map(\.url), ["https://second.example/"])

        windows.discard(first)
        XCTAssertTrue(other.usesFiles)
        XCTAssertTrue(other.record.rows.isEmpty)
        XCTAssertEqual(records.saved.map(\.id), [other.record.id])
        XCTAssertEqual(rows.files[space]?.tabs.map(\.url), ["https://second.example/"])
    }

    func testFreshLaunchUsesInjectedFilesBeforeConstructingWindows() throws {
        let store = MemoryDefaults()
        store.set(true, forKey: "tabs.mirror")
        let space = Space(id: UUID(), name: "Fresh", colour: 1, profile: Profile.personalID)
        let twin = UUID()
        let loose = Session.Entry(url: "https://loose.test", title: "", twinID: twin)
        let named = Session.Entry(url: "https://kept.test", title: "", name: "Kept")
        let rows = TestSessionRows()
        rows.files[space.id] = Session.Shape(tabs: [loose, named], active: 1)
        let first = WindowRecord(space: space.id)
        var sibling = WindowRecord(space: space.id)
        var copy = loose
        copy.name = "Same tab, named in the second window"
        sibling.rows[space.id.uuidString] = Session.Shape(tabs: [copy], active: 0)
        let records = TestWindowRecords([first, sibling])
        struct UnexpectedStart: ApplicationSource {
            let fallback: AppDependencies
            var desktop: any DesktopActivity { fallback.desktop }
            var journals: WindowJournals { fallback.journals }
            var proxy: BrowserProxy { fallback.proxy }
            var spotify: SpotifyPlayer { fallback.spotify }
            var updater: Updater { fallback.updater }
            var shortcuts: ShortcutStore { fallback.shortcuts }
            var directory: ProfileDirectory { fallback.directory }
            var preferences: Preferences { fallback.preferences }
            func makeSync(in windows: Browsers) -> SyncServices {
                XCTFail("A fresh launch must not initialize synchronization")
                return fallback.makeSync(in: windows)
            }
            func makeDependencies(in windows: Browsers) -> AppDependencies {
                XCTFail("A fresh launch must finish before services and windows start")
                return fallback
            }
        }
        let inputs = isolatedApplication()
        let windows = Browsers(pins: .isolated, feeds: OfflineFeeds(), records: records, sessions: rows,
                               performance: PerfLog(enabled: false), draws: ViewDraws(enabled: true), application: UnexpectedStart(fallback: inputs))
        XCTAssertTrue(windows.preferences === inputs.preferences)
        XCTAssertTrue(windows.directory === inputs.directory)
        XCTAssertTrue(windows.shortcuts === inputs.tools.shortcuts)
        windows.startFresh(spaces: [space], settings: store)
        XCTAssertEqual(rows.writes.map(\.space), [space.id])
        XCTAssertFalse(records.deferred)
        XCTAssertTrue(rows.writes.allSatisfy(\.immediately))
        let file = rows.read(space.id)
        XCTAssertEqual(file.tabs.map(\.url), [named.url])
        XCTAssertEqual(file.active, -1)
        XCTAssertEqual(records.saved.map(\.id), [first.id])
    }
}
