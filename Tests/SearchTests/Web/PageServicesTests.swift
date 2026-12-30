import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class PageServicesTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
    }

    func testAnUnattachedSurfaceDoesNotRetainItsWindowGraphOrProfiles() {
        weak var windows: Browsers?
        weak var pages: PageServices?
        weak var directory: ProfileDirectory?
        let view = autoreleasepool {
            let owner = Browsers.isolated(application: isolatedApplication())
            windows = owner
            pages = owner.pageServices
            directory = owner.pageServices.directory
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            return PageView(surface: owner.pageServices.surface, frame: .zero, configuration: configuration)
        }
        XCTAssertNil(windows)
        XCTAssertNil(pages)
        XCTAssertNil(directory)
        XCTAssertTrue(view.surface.views.contains(view))
        XCTAssertNil(view.surface.browser(for: nil))
    }

    func testIdenticalScriptSitesReuseOnlyTheirOwnApplicationsObject() {
        let a = isolatedWindows(), b = isolatedWindows()
        func cached(_ owner: Browsers, _ source: String, world: WKContentWorld? = nil) -> WKUserScript {
            owner.pageServices.loading.scripts.script(source, .atDocumentStart, mainFrameOnly: true, in: world ?? Web.world)
        }
        let first = cached(a, "1")
        XCTAssertTrue(cached(a, "1") === first)
        XCTAssertFalse(cached(b, "1") === first)
        XCTAssertFalse(cached(a, "1", world: .page) === first)
        _ = cached(b, "2")
        XCTAssertTrue(cached(a, "1") === first)
        XCTAssertFalse(cached(a, "2") === first)
        XCTAssertEqual(first.source, "1")
    }

    func testPreviewStoreAndWeakTabCountsAreOwnedByOneApplication() {
        let a = isolatedWindows(), b = isolatedWindows()
        let destination = b.makeWindow(record: WindowRecord())
        let before = b.pageServices.liveTabs.allObjects.count
        weak var released: Search.Tab?
        // The Objective-C snapshot returned by allObjects temporarily
        // retains each tab until the caller's autorelease pool drains.
        autoreleasepool {
            let preview = Search.Tab(services: a.pageServices, drawing: ())
            XCTAssertFalse(preview.store.isPersistent)
            XCTAssertTrue(preview.store === a.pageServices.drawingStore)
            XCTAssertFalse(preview.store === b.pageServices.drawingStore)
            let moved = Search.Tab(services: a.pageServices)
            released = moved
            XCTAssertTrue(a.pageServices.liveTabs.contains(moved))
            XCTAssertFalse(b.pageServices.liveTabs.contains(moved))
            moved.delegate = destination
            XCTAssertFalse(a.pageServices.liveTabs.contains(moved))
            XCTAssertTrue(b.pageServices.liveTabs.contains(moved))
            XCTAssertEqual(b.pageServices.liveTabs.allObjects.count, before + 1)
            moved.delegate = nil
        }
        XCTAssertNil(released)
        XCTAssertEqual(b.pageServices.liveTabs.allObjects.count, before)
    }

    private final class DelayedSignIns: PageLoadPrerequisite {
        var requests: [LoadGate] = []
        var cancellations = 0

        func beforeLoad(in store: WKWebsiteDataStore) -> AnyPublisher<Void, Never> {
            let gate = LoadGate()
            requests.append(gate)
            return gate.signal.handleEvents(receiveCancel: { [weak self] in
                self?.cancellations += 1
            }).eraseToAnyPublisher()
        }
    }

    func testOnlyTheLatestAddressCanStartAPageAfterSignIns() throws {
        let signIns = DelayedSignIns()
        let windows = isolatedWindows { $0.pages.loading.signIns = signIns }
        let tab = Tab(services: windows.pageServices, shy: true)
        defer { tab.close() }
        tab.go(to: try XCTUnwrap(URL(string: "https://first.example.test/")))
        tab.go(to: try XCTUnwrap(URL(string: "https://second.example.test/")))
        XCTAssertEqual(signIns.requests.count, 2)
        XCTAssertEqual(signIns.cancellations, 1)
        XCTAssertNil(tab.built)
        signIns.requests.first?.open()
        XCTAssertNil(tab.built)
        signIns.requests.last?.open()
        XCTAssertNotNil(tab.built)
        XCTAssertEqual(tab.address?.host, "second.example.test")
    }

    func testClosingWhileSignInsRestoreCancelsWithoutMakingAWebView() throws {
        let signIns = DelayedSignIns()
        let windows = isolatedWindows { $0.pages.loading.signIns = signIns }
        let tab = Tab(services: windows.pageServices, shy: true)
        tab.go(to: try XCTUnwrap(URL(string: "https://pending.example.test/")))
        XCTAssertEqual(signIns.requests.count, 1)
        tab.close()
        XCTAssertEqual(signIns.cancellations, 1)
        signIns.requests.first?.open()
        XCTAssertNil(tab.built)
    }

    func testTimingOutOnePageDoesNotReleaseAnotherWaiter() async {
        let gate = LoadGate()
        let timedOut = expectation(description: "only the page deadline")
        var departures = 0
        let first = gate.signal.firstSignal(within: 0.02).sink { timedOut.fulfill() }
        let other = gate.signal.sink { departures += 1 }
        defer { first.cancel(); other.cancel() }
        await fulfillment(of: [timedOut], timeout: 2)
        XCTAssertEqual(departures, 0)
        gate.open()
        gate.open()
        XCTAssertEqual(departures, 1)
        let late = gate.signal.sink { departures += 1 }
        late.cancel()
        XCTAssertEqual(departures, 2)
    }

    func testCancellingOnePageLeavesTheSharedShieldWaitIntact() {
        let shield = Shield(store: nil, settings: isolatedSettings())
        shield.setRestoringCustomFilters(true)
        var released = [Int]()
        let first = shield.readyForLoad.sink { released.append(1) }
        let second = shield.readyForLoad.sink { released.append(2) }
        XCTAssertTrue(released.isEmpty)
        first.cancel()
        shield.setRestoringCustomFilters(false)
        XCTAssertEqual(released, [2])
        let late = shield.readyForLoad.sink { released.append(3) }
        second.cancel()
        late.cancel()
        XCTAssertEqual(released, [2, 3])
    }

    func testPagePoliciesComeFromTheOwningApplicationBeforeAnyViewIsMade() {
        let left = isolatedWindows().pageServices
        let right = isolatedWindows().pageServices
        left.settings.set(true, forKey: Preferences.tabLinksKey)
        left.settings.set(true, forKey: Preferences.waitsKey)
        right.settings.set(true, forKey: Preferences.soundKey)
        let a = left.configuration(shy: true)
        let b = right.configuration(shy: true)
        XCTAssertTrue(a.preferences.tabFocusesLinks)
        XCTAssertFalse(b.preferences.tabFocusesLinks)
        XCTAssertEqual(a.mediaTypesRequiringUserActionForPlayback, .all)
        XCTAssertEqual(b.mediaTypesRequiringUserActionForPlayback, [])
        let host = "media.example"
        let sound = Autoplay(settings: left.settings)
        sound.set(true, for: host)
        XCTAssertTrue(sound.allowed(host))
        XCTAssertFalse(Autoplay(settings: right.settings).allowed(host))
        sound.set(false, for: host)
        XCTAssertFalse(sound.allowed(host))
    }

    func testSiteZoomSurvivesAWindowMoveAndNeverEscapesTheRegistry() throws {
        let one = isolatedWindows(), two = isolatedWindows()
        let a = one.makeWindow(record: WindowRecord())
        let b = one.makeWindow(record: WindowRecord())
        let first = Tab(services: a.pageServices, space: a.spaceID)
        a.prepare(first)
        let url = try XCTUnwrap(URL(string: "https://site.example/article"))
        first.restore(url: url, title: "A")
        defer { first.close() }
        XCTAssertNil(first.built)
        first.magnify(to: 1.25)
        let view = first.web
        b.prepare(first)
        XCTAssertTrue(first.web === view)
        XCTAssertTrue(view.surface === b.pageServices.surface)
        XCTAssertFalse(view.surface === two.pageServices.surface)
        XCTAssertTrue(b.pageServices.views.contains(view))
        XCTAssertFalse(two.pageServices.views.contains(view))
        XCTAssertTrue(b.pageServices.turns === a.pageServices.turns)
        XCTAssertEqual(b.defaults.double(forKey: "zoom.site.example"), 1.25)
        XCTAssertNil(two.preferences.store.object(forKey: "zoom.site.example"))
        let hidden = Tab(services: b.pageServices, shy: true)
        defer { hidden.close() }
        hidden.restore(url: url, title: "B")
        hidden.magnify(to: 1.5)
        XCTAssertEqual(a.defaults.double(forKey: "zoom.site.example"), 1.25)
    }

    @MainActor
    private final class Log {
        var started = [String]()
    }

    private struct Request: PageLoad {
        let log: Log
        let name: String
        var starts = true
        var replacement: String?

        func begin(in view: PageView) -> Bool {
            log.started.append(name)
            if let replacement { view.inTurn(Request(log: log, name: replacement)) }
            return starts
        }
    }

    func testColdNetworkRestoresOnlyItsOwnSurvivingStoresAndOnlyOnce() {
        let a = ProfileFixture([.first()]).make().websites
        let b = ProfileFixture([.first()]).make().websites
        let left = WebsiteNetwork(stores: a)
        let right = WebsiteNetwork(stores: b)
        let choices = CurrentValueSubject<Bool, Never>(false)
        left.follow(choices.eraseToAnyPublisher())
        right.follow(Just(false).eraseToAnyPublisher())
        let removed = UUID()
        let retained = a.profile(removed)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = retained
        let page = WKWebView(frame: .zero, configuration: configuration)
        let survivor = a.profile(UUID())
        let personal = a.profile(Profile.personalID)
        var restored = [ObjectIdentifier]()
        let watch = left.restorations.sink { restored.append(ObjectIdentifier($0)) }
        let outside = right.restorations.sink { _ in XCTFail("The second network must stay idle") }
        defer { watch.cancel(); outside.cancel() }
        choices.send(true)
        a.eraseProfile(removed)
        XCTAssertTrue(restored.isEmpty)
        XCTAssertFalse(left.networking)
        XCTAssertTrue(left.keepsSignIns)
        XCTAssertFalse(right.keepsSignIns)
        left.prepareNetwork()
        left.prepareNetwork()
        XCTAssertTrue(left.networking)
        XCTAssertFalse(right.networking)
        XCTAssertTrue(page.configuration.websiteDataStore === retained)
        XCTAssertFalse(restored.contains(ObjectIdentifier(retained)))
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(Set(restored), Set([ObjectIdentifier(personal), ObjectIdentifier(survivor)]))
        let later = a.profile(UUID())
        XCTAssertEqual(restored.last, ObjectIdentifier(later))
        XCTAssertEqual(restored.count, 3)
    }

    func testDiscardingANetworkReleasesItsPreferencesAndStoreObservers() {
        let stores = ProfileFixture([.first()]).make().websites
        let choices = CurrentValueSubject<Bool, Never>(false)
        weak var observed: WebsiteNetwork?
        do {
            let network = WebsiteNetwork(stores: stores)
            network.follow(choices.eraseToAnyPublisher())
            network.prepareOnFirstInput()
            observed = network
            XCTAssertNotNil(observed)
        }
        XCTAssertNil(observed)
        choices.send(true)
        _ = stores.profile(UUID())
    }

    func testOnlyConstructingAViewPreparesItsOwnNetwork() throws {
        let a = isolatedWindows()
        let b = isolatedWindows()
        let one = try XCTUnwrap(a.pageServices.connections as? TestPageConnections)
        let two = try XCTUnwrap(b.pageServices.connections as? TestPageConnections)
        XCTAssertFalse(one.prepared)
        XCTAssertFalse(two.prepared)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let page = PageView(surface: a.pageServices.surface, frame: .zero, configuration: configuration)
        XCTAssertTrue(one.prepared)
        XCTAssertFalse(two.prepared)
        withExtendedLifetime(page) {}
    }

    func testAReplacedRequestCannotReleaseItsSuccessorsTurn() {
        let services = isolatedWindows().pageServices
        services.settings.set(1, forKey: "load.turns")
        let a = Tab(services: services, shy: true)
        let b = Tab(services: services, shy: true)
        defer { b.close() }
        let log = Log()
        a.web.inTurn(Request(log: log, name: "old", starts: false, replacement: "new"))
        b.web.inTurn(Request(log: log, name: "waiting"))
        XCTAssertEqual(log.started, ["old", "new"])
        XCTAssertEqual(services.turns.loadingCount, 1)
        XCTAssertEqual(services.turns.waitingCount, 1)
        a.close()
        XCTAssertEqual(log.started, ["old", "new", "waiting"])
    }

    func testClosingTheLoadingTabHandsItsTurnBackWithoutTheTimeout() {
        let left = isolatedWindows().pageServices
        let right = isolatedWindows().pageServices
        for scope in [left, right] { scope.settings.set(1, forKey: "load.turns") }
        let a = Tab(services: left, shy: true)
        let b = Tab(services: left, shy: true)
        let c = Tab(services: right, shy: true)
        let d = Tab(services: left, shy: true)
        defer { b.close(); c.close() }
        let log = Log()
        a.web.inTurn(Request(log: log, name: "A"))
        b.web.inTurn(Request(log: log, name: "replaced"))
        d.web.inTurn(Request(log: log, name: "cancelled"))
        b.web.inTurn(Request(log: log, name: "B"))
        c.web.inTurn(Request(log: log, name: "C"))
        XCTAssertEqual(log.started, ["A", "C"])
        XCTAssertEqual(left.turns.waitingCount, 2)
        d.close()
        XCTAssertEqual(left.turns.waitingCount, 1)
        a.close()
        XCTAssertEqual(log.started, ["A", "C", "B"])
        XCTAssertEqual(left.turns.loadingCount, 1)
        XCTAssertEqual(right.turns.loadingCount, 1)
        XCTAssertEqual(left.turns.waitingCount, 0)
    }

    func testBringingAWaitingPageIntoSightBypassesTheBackgroundLimit() {
        let services = isolatedWindows().pageServices
        services.settings.set(1, forKey: "load.turns")
        let tabs = (0..<5).map { _ in Tab(services: services, shy: true) }
        defer { for tab in tabs { tab.close() } }
        let log = Log()
        for (n, tab) in tabs.enumerated() {
            tab.web.inTurn(Request(log: log, name: String(n), starts: n == 0 || n == 4))
        }
        services.turns.shown(tabs[3].web)
        XCTAssertEqual(log.started, ["0", "3"])
        services.turns.shown(tabs[0].web)
        XCTAssertEqual(log.started, ["0", "3", "1", "2", "4"])
        XCTAssertEqual(services.turns.loadingCount, 1)
        XCTAssertEqual(services.turns.waitingCount, 0)
    }
}
