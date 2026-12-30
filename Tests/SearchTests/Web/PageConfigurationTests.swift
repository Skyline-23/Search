import WebKit
import XCTest
@testable import Search

/// No browser, extension manager, persistent store or sign-in provider
/// is needed to check how page configuration selects a destination.
@MainActor
final class PageConfigurationTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private final class Setup: PageStores, PageConfigurationSettings, PagePoolSetup, PageExtensionSetup {
        let store: UserDefaults
        var sendsPrivacySignal = false
        var removesClickIDs = false
        var triesHTTPSFirst = false
        var allowsSystemPiP = false
        var current = UUID()
        private(set) var stores: [UUID: WKWebsiteDataStore] = [:]
        private(set) var pools = 0
        private(set) var profiles = [UUID]()
        private(set) var privatePages = [Bool]()

        init(store: UserDefaults) { self.store = store }

        func profile(of space: UUID) -> UUID { space }

        func profile(of store: WKWebsiteDataStore) -> UUID? {
            stores.first { $0.value === store }?.key
        }

        func store(for space: UUID) -> WKWebsiteDataStore {
            if let cached = stores[space] { return cached }
            let value = WKWebsiteDataStore.nonPersistent()
            stores[space] = value
            return value
        }

        func configure(_ configuration: WKWebViewConfiguration) { pools += 1 }

        func attach(_ config: WKWebViewConfiguration, profile: UUID, shy: Bool) {
            profiles.append(profile)
            privatePages.append(shy)
        }
    }

    func testConfigurationReadsItsDestinationAndPlaybackPolicyOnDemand() throws {
        _ = NSApplication.shared
        let suite = "page-configuration-" + UUID().uuidString
        let setup = try Setup(store: XCTUnwrap(UserDefaults(suiteName: suite)))
        defer { setup.store.removePersistentDomain(forName: suite) }
        let connections = TestPageConnections()
        let make = PageConfiguration(directory: setup, prefs: setup, connections: connections,
                                     processes: setup, extensions: setup)
        let parked = setup.current
        setup.current = UUID()
        XCTAssertTrue(setup.stores.isEmpty)
        XCTAssertEqual(setup.pools, 0)

        setup.store.set(true, forKey: Preferences.waitsKey)
        let first = make()
        XCTAssertTrue(first.websiteDataStore === setup.stores[setup.current])
        XCTAssertEqual(first.mediaTypesRequiringUserActionForPlayback, .all)
        setup.store.set(false, forKey: Preferences.waitsKey)
        setup.store.set(true, forKey: Preferences.soundKey)
        let restored = make(space: parked)
        XCTAssertTrue(restored.websiteDataStore === setup.stores[parked])
        XCTAssertEqual(restored.mediaTypesRequiringUserActionForPlayback, [])
        XCTAssertFalse(first.websiteDataStore === restored.websiteDataStore)

        let privatePage = make(shy: true, space: parked)
        let child = make(shy: true, space: parked, store: privatePage.websiteDataStore)
        XCTAssertTrue(child.websiteDataStore === privatePage.websiteDataStore)
        XCTAssertFalse(privatePage.websiteDataStore === restored.websiteDataStore)
        XCTAssertFalse(privatePage.websiteDataStore.isPersistent)
        XCTAssertEqual(setup.stores.count, 2)
        XCTAssertEqual(connections.attached, [ObjectIdentifier(first.websiteDataStore), ObjectIdentifier(restored.websiteDataStore)])
        XCTAssertEqual(connections.proxies, [ObjectIdentifier(child.websiteDataStore): parked])
        XCTAssertEqual(setup.pools, 4)
        if #available(macOS 15.4, *) {
            XCTAssertEqual(setup.profiles, [setup.current, parked, parked, parked])
            XCTAssertEqual(setup.privatePages, [false, false, true, true])
        }
    }
}
