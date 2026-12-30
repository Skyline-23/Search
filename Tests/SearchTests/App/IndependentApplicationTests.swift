import Combine
import SitePermissions
import WebKit
import XCTest
@testable import Search

@MainActor
final class IndependentApplicationTests: XCTestCase {
    func testRemovingOnePackageClearsOnlyItsOwnHandles() {
        let first = TestPackagePreferences(), second = TestPackagePreferences()
        let a = first.open("one"), b = first.open("two"), c = second.open("one")
        a.set(true, forKey: "docked")
        b.set("left", forKey: "side")
        c.set("bottom", forKey: "side")
        XCTAssertTrue(a === first.open("one"))
        XCTAssertNil(c.object(forKey: "docked"))
        first.remove("one")
        XCTAssertNil(a.object(forKey: "docked"))
        XCTAssertFalse(a === first.open("one"))
        XCTAssertEqual(first.open("two").string(forKey: "side"), "left")
        XCTAssertEqual(second.open("one").string(forKey: "side"), "bottom")
    }

    func testRecordingStopsAndDismissalsStayWithTheOwningApplication() {
        _ = NSApplication.shared
        let a = isolatedWindows(), b = isolatedWindows()
        let first = a.pageServices.extensions.indicator, second = b.pageServices.extensions.indicator
        let row = RecordingLine(id: "site", name: "Sample", what: "is recording", dismissible: true)
        first.update([row])
        second.update([row])
        first.dismiss(row.id)
        XCTAssertTrue(first.shown.isEmpty)
        XCTAssertEqual(second.shown, [row])
        var stops = [String]()
        let one = first.stopRequests.sink { stops.append($0) }
        let two = second.stopRequests.sink { _ in XCTFail("Stop sent to another application") }
        let extra = first.stopRequests.sink { _ in }
        defer { one.cancel(); two.cancel() }
        first.stop(row.id)
        extra.cancel()
        first.stop(row.id)
        XCTAssertEqual(stops, [row.id, row.id])
    }

    func testAHostedPillCannotRetainItsController() {
        _ = NSApplication.shared
        weak var reference: RecordingIndicator?
        autoreleasepool {
            let indicator = RecordingIndicator(windows: nil)
            reference = indicator
            indicator.update([RecordingLine(id: "id", name: "Sample", what: "is recording", dismissible: false)])
            indicator.update([])
        }
        XCTAssertNil(reference)
    }

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
    }

    func testFreshApplicationsShareNeitherProvidersNorDataForTheSameProfile() throws {
        let a = isolatedWindows()
        let b = isolatedWindows()
        let one = a.makeWindow(record: WindowRecord())
        let two = a.makeWindow(record: WindowRecord())
        let other = b.makeWindow(record: WindowRecord())
        defer { one.closeAll(); two.closeAll(); other.closeAll() }

        XCTAssertEqual(one.spaceID, other.spaceID)
        XCTAssertTrue(one.history === two.history)
        XCTAssertTrue(one.bookmarks === two.bookmarks)
        XCTAssertTrue(one.signIn.apple === two.signIn.apple)
        XCTAssertTrue(one.signIn.apple === a.appleKeeper)
        XCTAssertFalse(a.appleKeeper === b.appleKeeper)
        XCTAssertTrue(one.signIn.passkeys === one.pageServices.passkeys)
        XCTAssertFalse(one.signIn.apple === other.signIn.apple)
        XCTAssertFalse(one.signIn.passkeys === other.signIn.passkeys)
        XCTAssertFalse(one.webPermissions.trust === other.webPermissions.trust)
        XCTAssertFalse(one.webPermissions.certificates === other.webPermissions.certificates)
        XCTAssertFalse(one.webPermissions.portal === other.webPermissions.portal)
        XCTAssertFalse(one.history === other.history)
        XCTAssertFalse(one.bookmarks === other.bookmarks)
        XCTAssertFalse(one.directory.store(for: one.spaceID) === other.directory.store(for: other.spaceID))
        XCTAssertFalse(one.pageServices.display.icons === other.pageServices.display.icons)
        XCTAssertFalse(one.pageServices.loading.shield === other.pageServices.loading.shield)
        XCTAssertTrue(one.pageServices.loading.filters === two.pageServices.loading.filters)
        XCTAssertFalse(one.pageServices.loading.filters === other.pageServices.loading.filters)
        one.pageServices.loading.shield.pause("paused.example", true)
        XCTAssertTrue(two.pageServices.loading.shield.isPaused(on: "paused.example"))
        XCTAssertFalse(other.pageServices.loading.shield.isPaused(on: "paused.example"))
        XCTAssertTrue(one.pageServices.handlers.drafts === two.pageServices.handlers.drafts)
        XCTAssertTrue(one.pageServices.handlers.ambient === two.pageServices.handlers.ambient)
        XCTAssertFalse(one.pageServices.handlers.drafts === other.pageServices.handlers.drafts)
        XCTAssertFalse(one.pageServices.handlers.ambient === other.pageServices.handlers.ambient)
        XCTAssertFalse(one.pageServices.panels === other.pageServices.panels)
        XCTAssertFalse(one.webPermissions.notifications === other.webPermissions.notifications)

        one.fileTransfers.imports.beginTermination()
        XCTAssertTrue(two.fileTransfers.imports.isTerminating)
        XCTAssertFalse(other.fileTransfers.imports.isTerminating)
        XCTAssertFalse(one.fileTransfers.exports === other.fileTransfers.exports)
        XCTAssertTrue(one.shortcuts.commandSource === a.pageServices.extensions)
        XCTAssertTrue(other.shortcuts.commandSource === b.pageServices.extensions)
        one.shortcuts.clear("file.newTab")
        XCTAssertNil(two.shortcuts.key(for: "file.newTab"))
        XCTAssertNotNil(other.shortcuts.key(for: "file.newTab"))
        XCTAssertNil(other.defaults.object(forKey: "shortcuts"))
        one.prefs.darkensPages = true
        XCTAssertTrue(two.pageServices.display.appearance.on)
        XCTAssertFalse(other.pageServices.display.appearance.on)
        one.pageServices.display.appearance.pause(true)
        XCTAssertTrue(two.pageServices.display.appearance.paused)
        XCTAssertFalse(other.pageServices.display.appearance.paused)
        one.pageServices.display.appearance.choose(false, for: "scope.example", native: false)
        XCTAssertEqual(two.pageServices.display.appearance.sites["scope.example"], false)
        XCTAssertNil(other.defaults.object(forKey: "dusk.sites"))
        XCTAssertNil(other.pageServices.display.appearance.sites["scope.example"])
    }

    func testSpaceSelectionAndReorderingStayInTheOwningDomain() {
        let left = isolatedWindows()
        let right = isolatedWindows()
        let work = Space(id: UUID(), name: "Work", colour: 2)
        for app in [left, right] {
            app.directory.replace([.first(), work])
            app.preferences.usesSpaces = true
        }
        let window = left.makeWindow(record: WindowRecord())
        left.register(window)
        window.switchSpace(to: work.id)
        window.moveSpace(work.id, to: 0)
        let key = "space.current.\(window.profileID.uuidString)"
        XCTAssertEqual(window.spaceID, work.id)
        XCTAssertEqual(left.preferences.store.string(forKey: key), work.id.uuidString)
        XCTAssertTrue(left.preferences.store.bool(forKey: "spaces.orderKept"))
        XCTAssertNil(right.preferences.store.string(forKey: key))
        XCTAssertNil(right.preferences.store.object(forKey: "spaces.orderKept"))
        XCTAssertEqual(right.directory.rows.all.map(\.id), [Space.firstID, work.id])
    }

    func testPrivatePagesUseTheirProfileProxyWithoutRegisteringForNotifications() throws {
        let a = isolatedWindows()
        let b = isolatedWindows()
        let pages = a.pageServices
        let network = try XCTUnwrap(pages.connections as? TestPageConnections)
        let outside = try XCTUnwrap(b.pageServices.connections as? TestPageConnections)
        let regular = pages.configuration(space: Space.firstID)
        let privatePage = pages.configuration(shy: true, space: Space.firstID)
        let open = ObjectIdentifier(regular.websiteDataStore)
        let secret = ObjectIdentifier(privatePage.websiteDataStore)
        XCTAssertNotEqual(open, secret)
        XCTAssertEqual(network.proxies, [secret: Profile.personalID])
        XCTAssertEqual(network.attached, [open])
        XCTAssertTrue(regular.urlSchemeHandler(forURLScheme: LocalServers.scheme) === network)
        XCTAssertTrue(privatePage.urlSchemeHandler(forURLScheme: LocalServers.scheme) === network)
        XCTAssertTrue(outside.proxies.isEmpty)
        XCTAssertTrue(outside.attached.isEmpty)

        let tab = Search.Tab(services: pages)
        let privateTab = Search.Tab(services: pages, shy: true)
        XCTAssertTrue(network.provided.isEmpty)
        _ = privateTab.web
        XCTAssertTrue(network.provided.isEmpty)
        let page = tab.web
        XCTAssertEqual(network.provided, [ObjectIdentifier(page)])
        XCTAssertTrue(outside.provided.isEmpty)
    }

    func testWebKitReadsNotificationAnswersOnlyFromTheOwningApplication() {
        let a = isolatedWindows(), b = isolatedWindows()
        let one = a.makeWindow(record: WindowRecord())
        let other = b.makeWindow(record: WindowRecord())
        defer { one.closeAll(); other.closeAll() }

        let site = "https://alerts.example"
        let first = one.webPermissions.notifications
        let second = other.webPermissions.notifications
        let source = WKWebsiteDataStore.nonPersistent()
        one.prefs.siteNotifications = true
        other.prefs.siteNotifications = true
        one.setSitePermission(true, kind: .notifications, origin: site)
        other.setSitePermission(false, kind: .notifications, origin: site)
        XCTAssertEqual(first.permissions(source)[site] as? Bool, true)
        XCTAssertEqual(second.permissions(source)[site] as? Bool, false)

        one.prefs.siteNotifications = false
        XCTAssertEqual(first.permissions(source).count, 0)
        XCTAssertEqual(first.choices[site], true)
        other.setSitePermission(nil, kind: .notifications, origin: site)
        XCTAssertNil(second.choices[site])
        one.prefs.siteNotifications = true
        XCTAssertEqual(first.permissions(source)[site] as? Bool, true)
    }

    func testPreferenceEffectsAreSynchronousLocalAndCancellable() {
        let first = PreferenceEnvironment.isolated
        let other = PreferenceEnvironment.isolated
        let one = isolatedPreferences(environment: first)
        let two = isolatedPreferences(environment: other)
        var sent = [Bool]()
        let subscription = first.effects.sink {
            if case .spotify(let on) = $0 {
                XCTAssertEqual(one.store.bool(forKey: SpotifyPlayer.settingKey), on)
                sent.append(on)
            }
        }
        two.showsSpotifyPlayer = true
        XCTAssertTrue(sent.isEmpty)
        one.showsSpotifyPlayer = true
        XCTAssertEqual(sent, [true])
        subscription.cancel()
        one.showsSpotifyPlayer = false
        XCTAssertEqual(sent, [true])
    }

    func testCaptureEventsDoNotReachTheNextApplicationOrReplayAPage() {
        let first = isolatedWindows(), next = isolatedWindows()
        var calls = 0
        let page = WKWebView()
        let events = first.pageServices.capture
        let observation = events.requests.sink { event in
            guard case .screen(let web) = event else { return XCTFail("Expected a screen request") }
            XCTAssertTrue(page === web)
            calls += 1
        }
        let other = next.pageServices.capture.requests.sink { _ in XCTFail("Unrelated page") }
        events.send(.screen(page))
        XCTAssertEqual(calls, 1)
        observation.cancel()
        let late = events.requests.sink { _ in XCTFail("Unexpected replay") }
        late.cancel()
        events.send(.screen(page))
        XCTAssertEqual(calls, 1)
        other.cancel()
    }
}
