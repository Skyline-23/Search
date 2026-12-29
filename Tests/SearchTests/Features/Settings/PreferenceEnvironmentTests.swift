import Combine
import XCTest
@testable import Search

@MainActor
final class PreferenceEnvironmentTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func domain() throws -> UserDefaults {
        let name = "settings-\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return store
    }

    func testPinRowsAndFoldersSurviveReconstructionOnlyInTheSameDomain() {
        let store = isolatedSettings()
        let old = isolatedPreferences(store: store)
        old.sidebar = true
        old.listsPins = true
        old.pinFolders = false

        let again = isolatedPreferences(store: store)
        XCTAssertTrue(again.showsPinRows)
        XCTAssertFalse(again.showsPinFolders)
        again.pinFolders = true
        let restored = isolatedPreferences(store: store)
        XCTAssertTrue(restored.showsPinFolders)
        XCTAssertFalse(isolatedPreferences().listsPins)
        restored.sidebar = false
        XCTAssertFalse(restored.showsPinFolders)
        XCTAssertTrue(restored.listsPins)
        XCTAssertTrue(restored.pinFolders)
    }

    func testReadingAndChangingSettingsUsesOneApplicationDomain() throws {
        let first = try domain(), second = try domain()
        first.set(PageLimit.half.rawValue, forKey: PageLimit.key)
        first.set(SleepPace.sooner.rawValue, forKey: SleepPace.key)
        first.set(false, forKey: "privacy.gpc")
        second.set(true, forKey: "privacy.gpc")
        let a = Preferences(store: first, environment: .isolated)
        var changes = [Bool]()
        let monitor = a.$sendsPrivacySignal.sink { changes.append($0) }
        defer { monitor.cancel() }
        let b = Preferences(store: second, environment: .isolated)
        XCTAssertEqual(a.pageLimit, .half)
        XCTAssertEqual(b.pageLimit, .off)
        XCTAssertEqual(a.sleepPace, .sooner)
        XCTAssertEqual(b.sleepPace, .normal)
        XCTAssertFalse(a.sendsPrivacySignal)
        XCTAssertTrue(b.sendsPrivacySignal)
        a.sendsPrivacySignal = true
        b.sendsPrivacySignal = false
        XCTAssertEqual(changes, [false, true])
        XCTAssertTrue(first.bool(forKey: "privacy.gpc"))
        XCTAssertFalse(second.bool(forKey: "privacy.gpc"))
        XCTAssertTrue(a.sendsPrivacySignal)
        XCTAssertFalse(b.sendsPrivacySignal)
    }

    func testAnUnapprovedFileCannotEnableAutomationOrCreateAMark() throws {
        let store = try domain()
        let keys = ["agents", "bench", "scripting.setURL"]
        for key in keys { store.set(true, forKey: key) }
        var env = PreferenceEnvironment.isolated
        var checks = [PreferenceEnvironment.Permission]()
        env.permitted = { checks.append($0); return false }
        env.authorize = { _, _ in XCTFail("Reading settings must never grant permission") }
        let prefs = Preferences(store: store, environment: env)
        XCTAssertEqual(checks, [.bench, .agents, .setAddress])
        XCTAssertTrue(prefs.agentsRefused)
        XCTAssertTrue(prefs.benchRefused)
        XCTAssertFalse(prefs.agents || prefs.bench || prefs.scriptsSetAddress)
        for key in keys {
            XCTAssertFalse(store.bool(forKey: key))
            store.set(true, forKey: key)
        }
        store.set(!prefs.sidebar, forKey: "sidebar")
        prefs.reread()
        XCTAssertEqual(prefs.sidebar, store.bool(forKey: "sidebar"))
        XCTAssertFalse(prefs.agents || prefs.bench || prefs.scriptsSetAddress)
        XCTAssertEqual(checks.count, 3)
    }

    func testOnlyTheApprovedServiceStartsAndChangingItForgetsTrust() throws {
        let store = try domain()
        store.set(true, forKey: "agents")
        store.set(true, forKey: "bench")
        var env = PreferenceEnvironment.isolated
        var marks = [Bool]()
        var forgotten = 0
        env.permitted = { $0 == .agents }
        env.authorize = { permission, on in
            XCTAssertEqual(permission, .agents)
            marks.append(on)
        }
        env.forgetAgents = { forgotten += 1 }
        let prefs = Preferences(store: store, environment: env)
        XCTAssertTrue(prefs.agents)
        XCTAssertFalse(prefs.bench)
        XCTAssertTrue(marks.isEmpty)
        prefs.agents = false
        prefs.agents = true
        XCTAssertEqual(marks, [false, true])
        XCTAssertEqual(forgotten, 2)
    }
}
