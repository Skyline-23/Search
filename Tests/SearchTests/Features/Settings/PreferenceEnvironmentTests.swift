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

    func testStandaloneSettingsCannotRemoveAnotherFixturesTheme() async throws {
        let first = isolatedPreferences(environment: .isolated)
        let second = isolatedPreferences(environment: .isolated)
        XCTAssertNotEqual(first.downloads, second.downloads)
        let source = TestWorld.home.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        try Data([1, 2, 3]).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let copy = await first.homeImages.keep(source)
        let path = try XCTUnwrap(copy)
        defer { first.homeImages.forget(path) }
        second.homeImages.forget(path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testReadingAndChangingTextPreferencesStaysInTheApplication() throws {
        let first = isolatedPreferences()
        let second = isolatedPreferences()
        first.substitutions.toggle(.dashes, in: nil)
        XCTAssertTrue(first.substitutions.isOn(.dashes, in: nil))
        XCTAssertFalse(second.substitutions.isOn(.dashes, in: nil))

        let a = try domain(), b = try domain()
        for defaults in [a, b] {
            defaults.set(false, forKey: Substitution.quotes.key)
            defaults.set(false, forKey: MacTextPreferences.autocorrectKey)
        }
        let adapter = MacTextPreferences(defaults: a)
        adapter.setAutocorrect(true)
        adapter.toggle(.quotes, in: nil)
        XCTAssertTrue(adapter.isOn(.quotes, in: nil))
        XCTAssertTrue(a.bool(forKey: MacTextPreferences.autocorrectKey))
        XCTAssertFalse(b.bool(forKey: Substitution.quotes.key))
        XCTAssertFalse(b.bool(forKey: MacTextPreferences.autocorrectKey))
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

    func testMigrationRespectsExistingChoicesAndOnlyCarriesTheFirstLaunch() {
        let old = isolatedSettings()
        let fresh = isolatedSettings()
        old.set(true, forKey: "pins.list")
        old.set("older", forKey: "private-choice")
        old.set("ignore", forKey: "NSLegacyKey")
        old.set("ignore", forKey: "AppleLegacyKey")
        old.set("frame", forKey: "NSWindow Frame office-browser")
        fresh.set("newer", forKey: "private-choice")
        LaunchStorage.carryOver(from: old, into: fresh)
        XCTAssertTrue(fresh.bool(forKey: "pins.list"))
        XCTAssertEqual(fresh.string(forKey: "private-choice"), "newer")
        XCTAssertNil(fresh.object(forKey: "NSLegacyKey"))
        XCTAssertNil(fresh.object(forKey: "AppleLegacyKey"))
        XCTAssertEqual(fresh.string(forKey: "NSWindow Frame search"), "frame")
        fresh.removeObject(forKey: "pins.list")
        LaunchStorage.carryOver(from: old, into: fresh)
        XCTAssertNil(fresh.object(forKey: "pins.list"))
    }

    func testMigrationLeavesExistingHomesAndProbeDataAlone() throws {
        let files = FileManager.default
        let support = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: support) }
        let old = support.appendingPathComponent("Office Browser")
        let regular = Store.directory(in: support, world: nil)
        let probe = Store.directory(in: support, world: "red")
        XCTAssertEqual(LaunchStorage.suite(for: "test"), "com.officecommun.search.test")
        XCTAssertEqual(LaunchStorage.suite(for: "red"), "com.officecommun.search.test.red")
        XCTAssertNotEqual(regular, probe)
        for folder in [old, probe] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data([1]).write(to: old.appendingPathComponent("pins"))
        try Data([2]).write(to: probe.appendingPathComponent("pins"))
        LaunchStorage.migrateFolder(to: regular)
        XCTAssertEqual(try Data(contentsOf: regular.appendingPathComponent("pins")), Data([1]))
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        try Data([3]).write(to: old.appendingPathComponent("pins"))
        LaunchStorage.migrateFolder(to: regular)
        for (folder, value) in [(regular, 1), (probe, 2), (old, 3)] {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("pins")), Data([UInt8(value)]))
        }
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
        let permissions = TestPermissions()
        env.permissions = permissions
        let prefs = Preferences(store: store, environment: env)
        XCTAssertEqual(permissions.reads, [.bench, .agents, .setAddress])
        XCTAssertTrue(permissions.choices.isEmpty, "Reading settings must never grant permission")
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
        XCTAssertEqual(permissions.reads.count, 3)
        XCTAssertTrue(permissions.choices.isEmpty)
    }

    func testOnlyTheApprovedServiceStartsAndChangingItForgetsTrust() throws {
        let store = try domain()
        store.set(true, forKey: "agents")
        store.set(true, forKey: "bench")
        var env = PreferenceEnvironment.isolated
        let permissions = TestPermissions()
        permissions.approved.insert(.agents)
        env.permissions = permissions
        var forgotten = 0
        env.delivery = env.effects.sink { if case .forgetAgents = $0 { forgotten += 1 } }
        let prefs = Preferences(store: store, environment: env)
        XCTAssertTrue(prefs.agents)
        XCTAssertFalse(prefs.bench)
        XCTAssertTrue(permissions.choices.isEmpty)
        prefs.agents = false
        prefs.agents = true
        XCTAssertEqual(permissions.choices.map(\.permission), [.agents, .agents])
        XCTAssertEqual(permissions.choices.map(\.on), [false, true])
        XCTAssertEqual(forgotten, 2)
    }
}
