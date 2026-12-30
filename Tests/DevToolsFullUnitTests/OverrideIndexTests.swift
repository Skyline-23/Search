import WebKit
import XCTest
@testable import DevToolsFull

@MainActor
final class OverrideIndexTests: XCTestCase {
    private typealias Paused = PausedFolderRead<URL, OverrideIndex>
    private let path = "example.test/app.js"
    private let address = "https://example.test/app.js"

    private func overrides(_ reader: any OverrideIndexing) -> DeveloperLocalOverrides {
        DeveloperLocalOverrides(defaults: DevMemoryDefaults(), picker: InspectorTestFolders(), reader: reader,
                                             compiler: OverrideCompiler())
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func until(_ ready: () -> Bool, line: UInt = #line) async throws {
        let limit = ContinuousClock.now + .seconds(3)
        while !ready() && .now < limit { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertTrue(ready(), line: line)
    }

    private func snapshot(_ value: String) -> OverrideIndex {
        OverrideIndex(files: [.init(path: path)], text: [path: value])
    }

    func testReplacingAndClearingFoldersDiscardsOlderReads() async throws {
        let reader = Paused()
        defer { reader.finish(with: OverrideIndex()) }
        let store = overrides(reader)
        store.setFolder(try folder())
        try await until { reader.requests.count == 1 }
        store.setFolder(try folder())
        try await until { reader.requests.count == 2 }
        reader.complete(1, with: snapshot("current"))
        try await until { !store.isScanning }
        reader.complete(0, with: snapshot("stale"))
        try await until { reader.finished.contains(0) }
        XCTAssertEqual(store.activeContent(for: address), "current")
        store.scan()
        try await until { reader.requests.count == 3 }
        XCTAssertEqual(store.activeContent(for: address), "current")
        store.clearConfiguration()
        reader.complete(2, with: snapshot("late"))
        try await until { reader.finished.contains(2) }
        XCTAssertTrue(store.files.isEmpty)
        XCTAssertNil(store.activeContent(for: address))
        XCTAssertFalse(store.isScanning)
    }

    func testSavesAndDeletesTakePrecedenceOverReadInFlight() async throws {
        let reader = Paused()
        defer { reader.finish(with: OverrideIndex()) }
        let store = overrides(reader)
        let root = try folder()
        let removed = DeveloperLocalOverrides.File(path: "example.test/removed.js")
        store.setFolder(root)
        try await until { reader.requests.count == 1 }
        XCTAssertThrowsError(try store.saveHeaders(url: address, headers: [], in: root))
        try store.save(url: address, content: "first")
        try store.save(url: address, content: "latest")
        store.delete(removed)
        reader.complete(0, with: OverrideIndex(files: [removed, .init(path: path)],
                                               text: [path: "old", removed.path: "deleted"]))
        try await until { !store.isScanning }
        XCTAssertEqual(store.files.map(\.path), [path])
        XCTAssertEqual(store.activeContent(for: address), "latest")
        XCTAssertNil(store.text(of: removed))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8), "latest")
    }

    func testFolderReadDoesNotKeepInspectorAlive() async throws {
        let reader = Paused()
        defer { reader.finish(with: OverrideIndex()) }
        var store: DeveloperLocalOverrides? = overrides(reader)
        store?.setFolder(try folder())
        try await until { reader.requests.count == 1 }
        weak var pending: DeveloperLocalOverrides?
        pending = store
        XCTAssertNotNil(pending)
        store = nil
        XCTAssertNil(pending)
        reader.complete(0, with: snapshot("late"))
        try await until { reader.finished.contains(0) }
    }

    func testHeaderEditsDoNotFollowAFolderReplacement() async throws {
        let root = try folder()
        let other = try folder()
        let store = overrides(OverrideReader())
        let file = DeveloperLocalOverrides.File(path: "example.test/.headers")
        let rule = DeveloperHeaderOverrides.Header(name: "X-Test", value: "original")
        store.setFolder(root)
        try await until { !store.isScanning }
        try store.saveHeaders(url: address, headers: [rule], in: root)
        XCTAssertEqual(store.headerOverrides(for: address), [rule])
        let original = try Data(contentsOf: root.appendingPathComponent(file.path))
        store.setFolder(other)
        try await until { !store.isScanning }
        XCTAssertThrowsError(try store.saveHeaders(url: address, headers: [rule], in: root))
        XCTAssertThrowsError(try store.saveHeadersFile(file, text: "[]", in: root))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: other.path), [])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(file.path)), original)
    }

    func testAHeaderSheetBelongsToTheRequestingSession() async throws {
        _ = NSApplication.shared
        let picker = InspectorTestFolders()
        let tools = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil, folders: picker)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        let session = tools.open(web: web, panel: .network)
        let store = session.files.overrides
        let root = try folder()
        let rule = DeveloperHeaderOverrides.Header(name: "X-Test", value: "old")
        let rules = DeveloperHeaderOverrides.encode([.init(applyTo: "app.js", headers: [rule])])
        try DeveloperLocalOverrides.writeText(rules, to: root.appendingPathComponent("example.test/.headers"))
        store.overrideHeaders(url: address, response: [], session: session)
        let choices = try XCTUnwrap(picker.choices.first)
        choices.send(root)
        XCTAssertNil(session.headerEdit)
        try await until { !store.isScanning }
        let edit = try XCTUnwrap(session.headerEdit)
        XCTAssertEqual(edit.folder, root)
        guard case .request(let url, let rows) = edit.source else { return XCTFail("Expected a response editor") }
        XCTAssertEqual(url, address)
        XCTAssertEqual(rows.map(\.value), ["old"])
        tools.close()
        XCTAssertNil(session.headerEdit)
        store.overrideHeaders(url: address, response: [], session: session)
        XCTAssertNil(session.headerEdit)
    }

    func testDiskReadPreservesHeaderRulesAndFiltersHiddenFiles() async throws {
        let root = try folder()
        let store = overrides(OverrideReader())
        let rule = DeveloperHeaderOverrides.Header(name: "X-Test", value: "true")
        let rules = DeveloperHeaderOverrides.encode([.init(applyTo: "app.js", headers: [rule])])
        let headers = DeveloperLocalOverrides.File(path: "example.test/.headers")
        let invalid = DeveloperLocalOverrides.File(path: "other.test/.headers")
        for (file, content) in [("README", "root"), (".hidden/app.js", "hidden"), ("example.test/.temp", "hidden"),
                                (path, "active"), (headers.path, rules), (invalid.path, "invalid")] {
            try DeveloperLocalOverrides.writeText(content, to: root.appendingPathComponent(file))
        }
        store.setFolder(root)
        try await until { !store.isScanning }
        XCTAssertEqual(Set(store.files.map(\.path)), [path, headers.path, invalid.path])
        XCTAssertEqual(store.activeContent(for: address), "active")
        XCTAssertEqual(store.headerOverrides(for: address), [rule])
        XCTAssertEqual(store.ruleHeaders(for: address), [rule])
        XCTAssertNotNil(store.headerErrors[invalid.path])
        store.setEnabled(invalid, false)
        XCTAssertTrue(store.headerErrors.isEmpty)
        store.setEnabled(headers, false)
        XCTAssertTrue(store.headerOverrides(for: address).isEmpty)
        store.setEnabled(headers, true)
        XCTAssertEqual(store.headerOverrides(for: address), [rule])
        store.setFolder(try folder())
        XCTAssertTrue(store.headerFiles.isEmpty)
        XCTAssertNil(store.activeContent(for: address))
        try await until { !store.isScanning }
        XCTAssertTrue(store.files.isEmpty)
    }
}
