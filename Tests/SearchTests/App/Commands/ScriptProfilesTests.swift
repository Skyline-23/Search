import AppKit
import XCTest
@testable import Search

/// AppleScript's profiles (Scripting.swift, Search.sdef; idea 465): the
/// list a script reads, the profile in front, and setting it, which does
/// what File › Profile does. Called directly: no Apple event is sent, so no
/// running Search is ever spoken to.
@MainActor
final class ScriptProfilesTests: WindowTestCase {
    override class func setUp() {
        super.setUp()
        TestWorld.enter()
    }

    func testAWindowWithoutASlotOnlyAnswersForTheRegisteredScene() throws {
        _ = NSApplication.shared
        let one = testWindows.makeWindow(record: WindowRecord())
        let second = isolatedWindows().makeWindow(record: WindowRecord())
        registerForTest(one)
        registerForTest(second)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { one.window = nil; second.window = nil; window.close() }
        let tab = one.newTab()
        let other = second.newTab()
        one.window = window
        XCTAssertTrue(Scripting.shown(in: window).isEmpty)
        window.receiveScriptCommands(for: one)
        XCTAssertTrue(Scripting.shown(in: window).contains { $0 === tab })
        one.window = nil
        second.window = window
        XCTAssertTrue(Scripting.shown(in: window).isEmpty)
        window.receiveScriptCommands(for: second)
        XCTAssertTrue(Scripting.shown(in: window).contains { $0 === other })
        XCTAssertFalse(Scripting.shown(in: window).contains { $0 === tab })
    }

    func testProfilesListNamesIdsAndTheOneInFront() throws {
        let work = testWindows.directory.profiles.add(named: "Script Work")
        defer { testWindows.directory.profiles.delete(work.id) }
        let scripts = ScriptProfiles(windows: testWindows)
        let listed = scripts.scriptProfiles
        let other = ScriptProfiles(windows: isolatedWindows())
        XCTAssertNil(other.scriptProfile(id: work.id.uuidString))
        XCTAssertNil(other.scriptProfile(named: work.name))
        XCTAssertTrue(NSApplication.shared.responds(to: #selector(getter: NSApplication.scriptProfiles)))
        XCTAssertTrue(NSApplication.shared.responds(to: #selector(setter: NSApplication.scriptCurrentProfile)))
        XCTAssertEqual(listed.map(\.uniqueID), testWindows.directory.profiles.list.map(\.id.uuidString))
        XCTAssertEqual(listed.map(\.name), testWindows.directory.profiles.list.map(\.name))
        XCTAssertTrue(listed.contains { $0.uniqueID == work.id.uuidString && $0.name == "Script Work" })

        // The id stays through a rename; the name follows it.
        testWindows.directory.profiles.rename(work.id, to: "Script Renamed")
        let renamed = try XCTUnwrap(scripts.scriptProfiles.first { $0.uniqueID == work.id.uuidString })
        XCTAssertEqual(renamed.name, "Script Renamed")
        // Each one is found again by its id: `profile id "…"`, once
        // Search.sdef is loaded as the app loads it.
        try Self.loadDictionary()
        let app = try XCTUnwrap(NSScriptClassDescription(for: NSApplication.self))
        XCTAssertEqual(app.key(withAppleEventCode: FourCharCode("cPrf")), "scriptCurrentProfile")
        let profile = try XCTUnwrap(NSScriptClassDescription(for: ScriptProfile.self))
        XCTAssertEqual(profile.className, "profile")
        XCTAssertEqual(profile.key(withAppleEventCode: FourCharCode("ID  ")), "uniqueID")
        // Cocoa needs the application's scripting metadata on the test
        // receiver before it will call the name and ID accessors. Only
        // type information is shared. Each receiver has its own windows.
        NSClassDescription.register(app, for: ScriptProfiles.self)
        let specifier = try XCTUnwrap(renamed.objectSpecifier as? NSUniqueIDSpecifier)
        XCTAssertEqual(specifier.key, "scriptProfiles")
        XCTAssertEqual(specifier.uniqueID as? String, work.id.uuidString)
        XCTAssertEqual((specifier.objectsByEvaluating(withContainers: scripts) as? ScriptProfile)?.profileID, work.id)
        XCTAssertNil(specifier.objectsByEvaluating(withContainers: other))
        // `profile "Script Renamed"` finds it; `profile "Nope"` finds
        // nothing, which a script gets as "Can't get profile".
        let byName = NSNameSpecifier(containerClassDescription: app, containerSpecifier: nil,
                                     key: "scriptProfiles", name: "Script Renamed")
        XCTAssertEqual((byName.objectsByEvaluating(withContainers: scripts) as? ScriptProfile)?.profileID, work.id)
        XCTAssertNil(byName.objectsByEvaluating(withContainers: other))
        let unknown = NSNameSpecifier(containerClassDescription: app, containerSpecifier: nil,
                                      key: "scriptProfiles", name: "Nope")
        XCTAssertNil(unknown.objectsByEvaluating(withContainers: scripts))
    }

    /// Search.sdef, read by Cocoa scripting as it reads Search.app's
    /// (build.sh puts it there). The loader for an sdef isn't public: the
    /// check is skipped where it is gone.
    private static func loadDictionary() throws {
        guard NSScriptClassDescription(for: ScriptProfile.self) == nil else { return }
        let sdef = RepositoryFiles.root.appendingPathComponent("Search.sdef")
        let registry = NSScriptSuiteRegistry.shared()
        let load = NSSelectorFromString("_loadSuitesFromSDEFData:bundle:")
        guard registry.responds(to: load) else { throw XCTSkip("no sdef loader in this macOS") }
        registry.perform(load, with: try Data(contentsOf: sdef) as NSData, with: Bundle.main)
    }

    func testAProfileIsFoundByItselfItsIdOrItsName() {
        let work = testWindows.directory.profiles.add(named: "Script Lookup")
        defer { testWindows.directory.profiles.delete(work.id) }
        let profiles = testWindows.directory.profiles
        XCTAssertEqual(Scripting.profileID(for: ScriptProfile(work.id, in: profiles), in: profiles.list), work.id)
        XCTAssertEqual(Scripting.profileID(for: work.id.uuidString, in: profiles.list), work.id)
        XCTAssertEqual(Scripting.profileID(for: "Script Lookup", in: profiles.list), work.id)
        XCTAssertEqual(Scripting.profileID(for: "script lookup", in: profiles.list), work.id)
        XCTAssertEqual(Scripting.profileID(for: "Personal", in: profiles.list), Profile.personalID)
        // Nothing for a profile that isn't there, or isn't any more.
        XCTAssertNil(Scripting.profileID(for: "No Such Profile", in: profiles.list))
        XCTAssertNil(Scripting.profileID(for: UUID().uuidString, in: profiles.list))
        XCTAssertNil(Scripting.profileID(for: ScriptProfile(UUID(), in: profiles), in: profiles.list))
        XCTAssertNil(Scripting.profileID(for: "", in: profiles.list))
        XCTAssertNil(Scripting.profileID(for: nil, in: profiles.list))
        XCTAssertNil(Scripting.profileID(for: 3, in: profiles.list))
    }

    func testSettingTheCurrentProfileSwitchesAndAnUnknownOneChangesNothing() throws {
        let prefs = testWindows.preferences
        let oneWindow = prefs.profilesInOneWindow
        defer { prefs.profilesInOneWindow = oneWindow }
        prefs.profilesInOneWindow = false
        let work = testWindows.directory.profiles.add(named: "Script Switch")
        defer { testWindows.directory.profiles.delete(work.id) }
        let previous = testWindows.focus.browser
        defer { testWindows.focus.set(previous) }
        let personal = testWindows.makeWindow(record: WindowRecord(space: Space.firstID))
        // Its window closed and let go, not only its tabs: left open, it
        // was still on the list for every test after (SidePanelPrivacyTests
        // "a window was shown", SidePanelRetirementTests' last window).
        defer { testWindows.discard(personal) }
        testWindows.open(personal, frame: nil)
        testWindows.focus.set(personal)

        let app = ScriptProfiles(windows: testWindows)
        XCTAssertEqual((app.scriptCurrentProfile as? ScriptProfile)?.profileID, Profile.personalID)

        app.scriptCurrentProfile = "No Such Profile"
        XCTAssertEqual(testWindows.front.map(\.profileID), Profile.personalID)

        app.scriptCurrentProfile = "Script Switch"
        let opened = try XCTUnwrap(testWindows.all.last { $0.profileID == work.id })
        defer { testWindows.discard(opened) }
        testWindows.focus.set(opened)
        XCTAssertEqual((app.scriptCurrentProfile as? ScriptProfile)?.profileID, work.id)

        // Back by the profile itself: Personal's window, not a new one.
        let count = testWindows.all.count
        app.scriptCurrentProfile = ScriptProfile(Profile.personalID, in: testWindows.directory.profiles)
        XCTAssertEqual(testWindows.all.count, count)
    }
}

private extension FourCharCode {
    init(_ code: String) { self = code.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }
}
