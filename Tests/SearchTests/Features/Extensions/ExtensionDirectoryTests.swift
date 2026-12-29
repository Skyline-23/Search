import AppKit
import WebKit
import XCTest
@testable import Search

@available(macOS 15.4, *)
@MainActor
final class ExtensionDirectoryTests: WindowTestCase {
    func testTwoRegistriesWithTheSameProfileKeepWindowsAndGesturesApart() throws {
        _ = NSApplication.shared
        let other = isolatedWindows()
        let first = testWindows.makeWindow(record: WindowRecord())
        let second = other.makeWindow(record: WindowRecord())
        registerForTest(first)
        registerForTest(second)

        let a = first.extensionOwner
        let b = second.extensionOwner
        XCTAssertEqual(a.profile, b.profile)
        XCTAssertTrue(a.browser === first)
        XCTAssertTrue(b.browser === second)
        XCTAssertFalse(a.controller === b.controller)
        XCTAssertFalse(a.proxyAuth === b.proxyAuth)
        XCTAssertFalse(a.capture === b.capture)
        XCTAssertFalse(a.offscreen === b.offscreen)
        let scripts = try XCTUnwrap(a.pageScripts)
        XCTAssertTrue(testWindows.pageServices.extensions.ownsPages(scripts))
        XCTAssertFalse(other.pageServices.extensions.ownsPages(scripts))
        XCTAssertFalse(try XCTUnwrap(a.controller.configuration.defaultWebsiteDataStore).isPersistent)
        XCTAssertNotEqual(a.package("same-id"), b.package("same-id"))

        let key = "same-id"
        a.defaults.set(true, forKey: key)
        a.clicked[key] = Date()
        a.pressed[key] = Date()
        a.touched[key] = Date()
        XCTAssertTrue(a.justUsed(key))
        XCTAssertFalse(b.justUsed(key))
        XCTAssertNil(b.pressed[key])
        XCTAssertNil(b.defaults.object(forKey: key))
    }

    func testDeletingASeparateProfileCannotRedirectAnImportOrErasePersonal() throws {
        let registry = isolatedWindows { $0.preferences.profileExtensions = true }
        let profiles = registry.directory.profiles
        let work = profiles.add(named: "Work")
        let personal = Profile.personalID
        let directory = registry.pageServices.extensions
        let home = directory.owner(for: personal)
        let other = try XCTUnwrap(directory.importTarget(work.id, from: personal))
        XCTAssertFalse(home === other)
        XCTAssertTrue(other === directory.importTarget(nil, from: work.id))
        home.defaults.set("keep", forKey: "probe")
        other.defaults.set("delete", forKey: "probe")
        let item = other.package("fixture")
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)

        registry.preferences.profileExtensions = false
        XCTAssertTrue(directory.separate, "Existing web views keep their controllers until a restart")
        profiles.delete(work.id)
        XCTAssertNil(directory.importTarget(work.id, from: personal))
        XCTAssertNil(directory.importTarget(nil, from: work.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.path))
        XCTAssertNil(other.defaults.object(forKey: "probe"))
        XCTAssertTrue(home === directory.owner(for: personal))
        XCTAssertEqual(home.defaults.string(forKey: "probe"), "keep")
    }

    func testDeletingASharingProfileKeepsTheControllerAndItsSettings() {
        let directory = testWindows.pageServices.extensions
        let work = testWindows.directory.profiles.add(named: "Work")
        let home = testExtensions
        XCTAssertTrue(home === directory.owner(for: work.id))
        home.defaults.set("keep", forKey: "probe")
        testWindows.preferences.profileExtensions = true
        testWindows.directory.profiles.delete(work.id)
        XCTAssertFalse(directory.separate)
        XCTAssertTrue(home === testExtensions)
        XCTAssertEqual(home.defaults.string(forKey: "probe"), "keep")
    }
}
