import WebKit
import XCTest
@testable import Search

@MainActor
final class PageServicesTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() { _ = NSApplication.shared }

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
        XCTAssertTrue(b.pageServices.views.contains(view))
        XCTAssertFalse(two.pageServices.views.contains(view))
        XCTAssertTrue(b.pageServices.turns === a.pageServices.turns)
        XCTAssertEqual(b.defaults.double(forKey: "zoom.site.example"), 1.25)
        XCTAssertNil(two.application.defaults.object(forKey: "zoom.site.example"))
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
