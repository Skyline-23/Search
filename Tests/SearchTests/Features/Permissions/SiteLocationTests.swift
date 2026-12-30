import AppKit
import Combine
import CoreLocation
import NativeMessaging
@testable import SitePermissions
import WebKit
import XCTest
@testable import Search

@MainActor
final class SiteLocationTests: WindowTestCase {
    private final class Source: LocationSource {
        let locator = Locator()
        var opened = 0

        func makeLocator() -> any Locating {
            opened += 1
            return locator
        }
    }

    private final class Locator: Locating {
        var status: CLAuthorizationStatus = .notDetermined
        var precise = false
        var asked = 0
        var started = 0
        var stopped = 0
        let changes = PassthroughSubject<LocationEvent, Never>()
        var events: AnyPublisher<LocationEvent, Never> { changes.eraseToAnyPublisher() }

        func ask() { asked += 1 }
        func start() { started += 1 }
        func stop() { stopped += 1 }
    }

    func testPoolsAreSharedWithinOneRegistryAndSeparateBetweenRegistries() {
        _ = NSApplication.shared
        let other = isolatedWindows()
        let a = testWindows.pageServices, b = other.pageServices
        let first = a.configuration(shy: true)
        let second = a.configuration(shy: true)
        XCTAssertTrue(first.processPool === second.processPool)
        XCTAssertTrue(first.processPool === a.processes.pool)
        XCTAssertFalse(first.processPool === b.processes.pool)
        XCTAssertFalse(first.websiteDataStore === second.websiteDataStore)
    }

    func testMakingAPoolCannotAskForLocationOrObserveAnotherPool() {
        _ = NSApplication.shared
        let a = Source(), b = Source()
        let first = SiteLocation(source: a), second = SiteLocation(source: b)
        let pools = [PageProcesses(location: first, hosts: NativeHosts(), health: TestPageHealth()),
                     PageProcesses(location: second, hosts: NativeHosts(), health: TestPageHealth())]
        let pages = pools.map { $0.pool }
        defer { withExtendedLifetime(pages) {} }
        XCTAssertEqual(a.opened, 0)
        XCTAssertEqual(b.opened, 0)

        first.setPrecise(true)
        first.start()
        XCTAssertEqual(a.opened, 1)
        XCTAssertEqual(a.locator.asked, 1)
        XCTAssertTrue(a.locator.precise)
        XCTAssertEqual(a.locator.started, 0)
        a.locator.status = .authorizedAlways
        a.locator.changes.send(.authorization)
        XCTAssertEqual(a.locator.started, 1)
        first.stop()
        XCTAssertEqual(a.locator.stopped, 1)
        a.locator.changes.send(.authorization)
        XCTAssertEqual(a.locator.started, 1, "A late authorization change cannot restart a stopped page")
        first.start()
        XCTAssertEqual(a.opened, 1)
        XCTAssertEqual(a.locator.started, 2)
        first.stop()
        XCTAssertEqual(b.opened, 0)
        XCTAssertEqual(b.locator.asked, 0)
    }

    func testAnOutstandingWebKitClientCannotKeepAnAppAlive() {
        _ = NSApplication.shared
        let pool = WKProcessPool()
        weak var prior: SiteLocation?
        let link: WebKitProvider<SiteLocation>
        do {
            let site = SiteLocation(source: nil)
            prior = site
            link = WebKitProvider(site, in: pool, version: 1, callbacks: [])
            let info = link.table.load(fromByteOffset: MemoryLayout<UnsafeRawPointer>.stride, as: UnsafeRawPointer.self)
            XCTAssertTrue(WebKitProvider<SiteLocation>.client(info)?.owner === site)
        }
        XCTAssertTrue(link.pool === pool)
        XCTAssertNil(prior)
        XCTAssertNil(link.owner)
    }

    func testARefusalIsLocalAndOnlyReportedOncePerRequest() {
        let a = Source(), b = Source()
        let first = SiteLocation(source: a), second = SiteLocation(source: b)
        var received = 0
        let one = first.refused.sink { received += 1 }
        let two = second.refused.sink { XCTFail("Another application's location was refused") }
        defer { one.cancel(); two.cancel() }
        first.start()
        a.locator.status = .denied
        a.locator.changes.send(.authorization)
        a.locator.changes.send(.failed(CLError(.denied)))
        XCTAssertEqual(received, 1)
        first.stop()
        first.start()
        XCTAssertEqual(received, 2)
        first.stop()
        XCTAssertEqual(b.opened, 0)
    }
}
