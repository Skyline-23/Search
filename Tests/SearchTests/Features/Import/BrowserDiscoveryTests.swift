import Foundation
import XCTest
@testable import Search

final class BrowserDiscoveryTests: XCTestCase {
    private lazy var locations = isolatedImportLocations()

    func testAListingKeepsItsNamesAndSelectionUntilTheNextDiscovery() async throws {
        let imports = BrowserImports(locations: locations)
        let files = FileManager.default
        let root = locations.support.appendingPathComponent("Google/Chrome", isDirectory: true)
        func write(_ folder: String, _ seconds: TimeInterval) throws {
            let path = root.appendingPathComponent(folder, isDirectory: true)
            try files.createDirectory(at: path, withIntermediateDirectories: true)
            let file = path.appendingPathComponent("Bookmarks")
            try Data().write(to: file)
            try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: file.path)
        }
        try write("Profile 11", 20)
        try write("Profile 2", 30)
        try write("Guest Profile", 100)
        try write("System Profile", 110)
        let state = root.appendingPathComponent("Local State")
        try JSONSerialization.data(withJSONObject: [
            "profile": ["last_used": "Profile 11", "info_cache": ["Profile 11": ["name": "Work"]]]
        ]).write(to: state)
        let first = await imports.discover()
        let id = try XCTUnwrap(first.sources.first { $0.name == "Chrome" }?.id)
        XCTAssertEqual(first.profiles[id]?.map(\.name), ["Profile 2", "Work"])
        XCTAssertEqual(first.usual[id], "Profile 11")
        XCTAssertFalse(first.safari, "a fixture must not inspect the Mac's Applications folder")

        try files.removeItem(at: state)
        let second = await imports.discover()
        XCTAssertEqual(second.profiles[id]?.map(\.name), ["Profile 2", "Profile 11"])
        XCTAssertEqual(second.usual[id], "Profile 2", "only the visible profiles compete by date")

        try files.removeItem(at: root.appendingPathComponent("Profile 11"))
        let last = await imports.discover()
        XCTAssertEqual(last.profiles[id]?.map(\.id), ["Profile 2"])
        XCTAssertEqual(first.profiles[id]?.map(\.name), ["Profile 2", "Work"])
        XCTAssertEqual(first.usual[id], "Profile 11")
    }

    func testAProfileInTheRootIsDiscoveredAgainAfterTheDirectoryIsReplaced() throws {
        let files = FileManager.default
        let source = try XCTUnwrap(Chromium.known(in: locations).first { $0.name == "Chrome" })
        let root = source.root
        let missing = source.discovery
        XCTAssertTrue(missing.profiles.isEmpty)
        XCTAssertNotNil(missing.error)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("Bookmarks"))
        XCTAssertEqual(source.discovery.profiles.map(\.lastPathComponent), [root.lastPathComponent])

        try files.removeItem(at: root)
        let extensions = root.appendingPathComponent("Default/Extensions", isDirectory: true)
        try files.createDirectory(at: extensions, withIntermediateDirectories: true)
        let replaced = source.discovery
        XCTAssertNil(replaced.error)
        XCTAssertEqual(replaced.profiles.map(\.lastPathComponent), ["Default"])
    }

    func testExtensionOnlyProfileIsDiscoverable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("search-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let extensions = root.appendingPathComponent("Default/Extensions", isDirectory: true)
        let id = "dfpnncgnidnmgipnpgfgfdmanngkhblg"
        try FileManager.default.createDirectory(at: extensions.appendingPathComponent(id), withIntermediateDirectories: true)
        let source = Chromium.Source(locations: locations, authorizations: .init(), name: "Fixture", folder: "", service: "", account: "", app: "", rootOverride: root)

        XCTAssertEqual(source.profiles.map(\.lastPathComponent), ["Default"])
        XCTAssertEqual(Chromium.preview(of: source, profile: "Default").extensions, [id])
    }

    func testBrowserWithoutSupportedPasswordKeyKeepsOtherData() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("search-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = root.appendingPathComponent("Default", isDirectory: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try Data().write(to: profile.appendingPathComponent("Login Data"))
        try Data("{}".utf8).write(to: profile.appendingPathComponent("Bookmarks"))
        let source = Chromium.Source(locations: locations, authorizations: .init(), name: "Fixture", folder: "", service: "", account: "", app: "", importsPasswords: false, rootOverride: root)

        XCTAssertEqual(source.profiles.map(\.lastPathComponent), ["Default"])
        XCTAssertTrue(source.files().isEmpty)
        XCTAssertEqual(Chromium.preview(of: source, profile: nil).passwords, 0)
    }

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// The browsers added for coming from anywhere, found where they keep
    /// their data, and a Gecko profile found once however its folder is spelled.
    func testMoreBrowsersAreFoundOnceEach() async throws {
        let base = locations.support
        let made = ["Naver/Whale/Default", "Thorium/Default", "Yandex/YandexBrowser/Default",
                    "com.openai.atlas/browser-data/host/user-abc123", "Island/Default"]
        let gecko = ["Zen/Profiles/one.Default (release)", "LibreWolf/Profiles/lw.default", "Floorp/Profiles/fp.default",
                     "Waterfox/Profiles/wf.default", "MullvadBrowser/Profiles/mb.default-release"]
        defer { for top in ["Naver", "Thorium", "Yandex", "com.openai.atlas", "Island", "Zen", "LibreWolf", "Floorp", "Waterfox", "MullvadBrowser"] {
            try? FileManager.default.removeItem(at: base.appendingPathComponent(top))
        } }
        for folder in made {
            let at = base.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: at.appendingPathComponent("Bookmarks"))
        }
        for folder in gecko {
            let at = base.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
            try Data().write(to: at.appendingPathComponent("places.sqlite"))
        }
        let catalog = await BrowserImports(locations: locations).discover()
        let names = Set(catalog.sources.map(\.name))
        for name in ["Naver Whale", "Thorium", "Yandex", "ChatGPT Atlas", "Island", "Zen", "LibreWolf", "Floorp", "Waterfox", "Mullvad Browser"] {
            XCTAssertTrue(names.contains(name), name)
        }
        XCTAssertFalse(catalog.sources.first { $0.name == "Yandex" }?.importsPasswords ?? true)
        let atlas = try XCTUnwrap(catalog.sources.first { $0.name == "ChatGPT Atlas" })
        XCTAssertEqual(catalog.profiles[atlas.id]?.map(\.id), ["user-abc123"])
        let found = Dictionary(uniqueKeysWithValues: catalog.sources.map { ($0.name, $0.canBring) })
        XCTAssertEqual(found["Zen"], ["bookmarks", "history", "passwords", "spaces & pins", "open tabs"])
        XCTAssertEqual(found["LibreWolf"], ["bookmarks", "history", "passwords", "open tabs"])
        XCTAssertEqual(found["Yandex"], ["bookmarks", "history", "open tabs"])
        XCTAssertEqual(found["Thorium"], ["bookmarks", "history", "passwords", "open tabs"])
        XCTAssertEqual(catalog.sources.first { $0.name == "Zen" }?.canBringLine.hasPrefix("Bookmarks, history"), true)
        XCTAssertNil(found["Vivaldi"], "a browser that isn't here isn't listed")
        let zen = try XCTUnwrap(Mozilla.known(in: locations).first { $0.name == "Zen" })
        XCTAssertEqual(zen.files.count, 1, "\"zen\" and \"Zen\" are one folder here, and its profile is read once")
    }

    @MainActor
    func testChosenFolderIsIgnoredByTestRunsAndNeverPersisted() async throws {
        let application = isolatedApplication()
        let imports = application.fileTransfers.browsers
        let locations = imports.locations
        let source = try XCTUnwrap(Chromium.known(in: locations).first { $0.name == "Chrome" })
        let selected = locations.support.appendingPathComponent("other-browser", isDirectory: true)
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: selected.appendingPathComponent("Bookmarks"))

        let accepted = await imports.choose(selected, for: source)
        let found = await imports.discover()
        XCTAssertFalse(accepted)
        XCTAssertFalse(found.sources.contains { $0.name == source.name })
        XCTAssertEqual(source.root, locations.support.appendingPathComponent(source.folder, isDirectory: true))
        XCTAssertNil(application.defaults.string(forKey: "import.folder.\(source.name)"))
    }

    func testReadableEmptyAndMissingFoldersKeepDifferentResults() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var source = Chromium.Source(locations: locations, authorizations: .init(), name: "Fixture", folder: "", service: "", account: "", app: "")
        source.rootOverride = root
        let empty = source.discovery
        XCTAssertTrue(empty.profiles.isEmpty)
        XCTAssertNil(empty.error)
        XCTAssertTrue(Chromium.Unavailable(source: source, error: empty.error).message.contains("no browser profile"))

        source.rootOverride = root.appendingPathComponent("missing")
        let missing = source.discovery
        XCTAssertTrue(missing.profiles.isEmpty)
        XCTAssertNotNil(missing.error)
        XCTAssertTrue(Chromium.Unavailable(source: source, error: missing.error).message.contains("data folder was not found"))
    }

    func testDeniedFolderKeepsPermissionErrorAndRecoversAfterAccessIsRestored() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let profile = root.appendingPathComponent("Default")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: profile.appendingPathComponent("Bookmarks"))
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        var source = Chromium.Source(locations: locations, authorizations: .init(), name: "Fixture", folder: "", service: "", account: "", app: "")
        source.rootOverride = root
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
        let denied = source.discovery
        XCTAssertTrue(denied.profiles.isEmpty)
        XCTAssertNotNil(denied.error)
        let message = Chromium.Unavailable(source: source, error: denied.error).message
        XCTAssertTrue(message.contains("macOS hasn't allowed Search"))
        XCTAssertTrue(message.contains("for this session"))

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        XCTAssertNil(source.discovery.error)
        XCTAssertEqual(source.profiles.map(\.lastPathComponent), ["Default"])
        let recovered = try XCTUnwrap(source.profiles.first)
        XCTAssertEqual(try Data(contentsOf: recovered.appendingPathComponent("Bookmarks")), Data("{}".utf8))
    }

    func testDeniedProfileKeepsReadableSiblingAndReportsPermissionFailure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let denied = root.appendingPathComponent("Default")
        let readable = root.appendingPathComponent("Profile 1")
        for profile in [denied, readable] {
            try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: profile.appendingPathComponent("Bookmarks"))
        }
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path)
            try? FileManager.default.removeItem(at: root)
        }
        var source = Chromium.Source(locations: locations, authorizations: .init(), name: "Fixture", folder: "", service: "", account: "", app: "")
        source.rootOverride = root
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)

        let partial = source.discovery
        XCTAssertEqual(partial.profiles.map(\.lastPathComponent), ["Profile 1"])
        XCTAssertNotNil(partial.error)
        let message = Chromium.Unavailable(source: source, error: partial.error, partial: true).message
        XCTAssertTrue(message.contains("Some of Fixture's profiles"))
        XCTAssertTrue(message.contains("all of them"))

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path)
        let restored = source.discovery
        XCTAssertNil(restored.error)
        XCTAssertEqual(Set(restored.profiles.map(\.lastPathComponent)), ["Default", "Profile 1"])
    }

    func testOrdinaryRootFilesAndEmptyProfilesDoNotBecomeReadFailures() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Default"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: root.appendingPathComponent("Local State"))
        defer { try? FileManager.default.removeItem(at: root) }
        var source = Chromium.Source(locations: locations, authorizations: .init(), name: "Fixture", folder: "", service: "", account: "", app: "")
        source.rootOverride = root
        XCTAssertTrue(source.discovery.profiles.isEmpty)
        XCTAssertNil(source.discovery.error)
    }

    func testUnlistableProfileStillOffersKnownReadableFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let profile = root.appendingPathComponent("Default")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: profile.appendingPathComponent("Bookmarks"))
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: profile.path)
            try? FileManager.default.removeItem(at: root)
        }
        var source = Chromium.Source(locations: locations, authorizations: .init(), name: "Fixture", folder: "", service: "", account: "", app: "")
        source.rootOverride = root
        // Traversal and a known file remain readable even without listing the directory.
        try FileManager.default.setAttributes([.posixPermissions: 0o100], ofItemAtPath: profile.path)
        let partial = source.discovery
        XCTAssertEqual(partial.profiles.map(\.lastPathComponent), ["Default"])
        XCTAssertNotNil(partial.error)
        XCTAssertEqual(try source.data("Bookmarks", in: profile), Data("{}".utf8))
    }

}
