import Combine
import XCTest
@testable import DevToolsFull

@MainActor
final class InspectorTestFolders: InspectorFolders {
    private(set) var purposes: [InspectorFolder] = []
    private(set) var choices: [PassthroughSubject<URL, Never>] = []

    func choose(_ purpose: InspectorFolder) -> AnyPublisher<URL, Never> {
        purposes.append(purpose)
        let choice = PassthroughSubject<URL, Never>()
        choices.append(choice)
        return choice.eraseToAnyPublisher()
    }
}

@MainActor
final class InspectorFolderTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    func testReplacementAndClearDiscardLateOverrideChoices() throws {
        let root = try folder()
        let picker = InspectorTestFolders()
        let store = DeveloperLocalOverrides(defaults: DevMemoryDefaults(), picker: picker, reader: OverrideReader(),
                                             compiler: OverrideCompiler())
        store.overrideContent(url: "https://example.test/drop.js", content: "stale", session: nil)
        store.chooseFolder()
        picker.choices[0].send(root)
        XCTAssertNil(store.folder)
        store.clearConfiguration()
        picker.choices[1].send(root)
        XCTAssertNil(store.folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testOnlyAnAcceptedSelectionWritesAndOnlyOnce() throws {
        let root = try folder()
        let other = try folder()
        let picker = InspectorTestFolders()
        let store = DeveloperLocalOverrides(defaults: DevMemoryDefaults(), picker: picker, reader: OverrideReader(),
                                             compiler: OverrideCompiler())
        let url = "https://example.test/sample.js"
        store.overrideContent(url: url, content: "cancelled", session: nil)
        picker.choices[0].send(completion: .finished)
        XCTAssertNil(store.folder)
        store.overrideContent(url: url, content: "selected", session: nil)
        XCTAssertEqual(picker.purposes, [.overrides, .overrides])
        picker.choices[1].send(root)
        picker.choices[1].send(other)
        XCTAssertEqual(store.folder, root)
        XCTAssertEqual(store.activeContent(for: url), "selected")
        let file = root.appendingPathComponent("example.test/sample.js")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "selected")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: other.path), [])
    }

    func testWorkspaceAndOverridePickersHaveIndependentLifetimes() throws {
        let root = try folder()
        let picker = InspectorTestFolders()
        let files = DeveloperSourceFiles(defaults: DevMemoryDefaults(), inspection: DeveloperInspection(), folders: picker)
        files.workspace.chooseFolder(for: "file:///temporary")
        XCTAssertTrue(picker.choices.isEmpty)
        files.workspace.chooseFolder(for: "https://old.test/path")
        files.workspace.chooseFolder(for: "https://example.test/path")
        files.overrides.chooseFolder()
        XCTAssertEqual(picker.purposes, [.workspace(origin: "https://old.test"),
                                          .workspace(origin: "https://example.test"), .overrides])
        picker.choices[0].send(root)
        picker.choices[2].send(completion: .finished)
        XCTAssertTrue(files.workspace.folders.isEmpty)
        picker.choices[1].send(root)
        XCTAssertEqual(files.workspace.folders.map(\.origin), ["https://example.test"])
        XCTAssertNil(files.overrides.folder)
    }

    func testClosedHostCannotReceiveAPendingFolder() throws {
        let root = try folder()
        let picker = InspectorTestFolders()
        weak var prior: DeveloperLocalOverrides?
        do {
            let tools = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil, folders: picker)
            let store = tools.files.overrides
            prior = store
            store.overrideContent(url: "https://old.test/stale.js", content: "late", session: nil)
            XCTAssertNotNil(prior)
        }
        XCTAssertNil(prior)
        picker.choices[0].send(root)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }
    func testAnEditCannotSwitchFromAWorkspaceToAnotherFolderOrOverride() async throws {
        let root = try folder(), replacement = try folder(), overrides = try folder()
        let files = DeveloperSourceFiles(defaults: DevMemoryDefaults(), inspection: DeveloperInspection(),
                                         folders: InspectorTestFolders())
        let host = "https://example.test", url = host + "/sample.js"
        let first = root.appendingPathComponent("sample.js")
        let second = replacement.appendingPathComponent("sample.js")
        try "first".write(to: first, atomically: true, encoding: .utf8)
        try "other".write(to: second, atomically: true, encoding: .utf8)
        files.workspace.add(root, origin: host)
        let original = try await destination(url, files: files)
        try original.save("changed", url: url, css: false, page: nil, files: files)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "changed")
        files.workspace.remove(try XCTUnwrap(files.workspace.folders.first))
        files.overrides.setFolder(overrides)
        XCTAssertThrowsError(try original.save("lost", url: url, css: false, page: nil, files: files))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: overrides.path), [])
        files.workspace.add(replacement, origin: host)
        let other = try await destination(url, files: files)
        XCTAssertNotEqual(original, other)
        XCTAssertThrowsError(try original.save("wrong", url: url, css: false, page: nil, files: files))
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "other")

        try files.overrides.save(url: url, content: "overridden")
        let override = try XCTUnwrap(SourceEditDestination.resolve(url, page: nil, in: files))
        XCTAssertEqual(override, .overrides(overrides))
        XCTAssertThrowsError(try other.save("wrong", url: url, css: false, page: nil, files: files))
        try override.save("updated", url: url, css: false, page: nil, files: files)
        files.overrides.clearConfiguration()
        XCTAssertThrowsError(try override.save("wrong", url: url, css: false, page: nil, files: files))
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "other")
        XCTAssertEqual(try String(contentsOf: overrides.appendingPathComponent("example.test/sample.js"),
                                  encoding: .utf8), "updated")
    }

    private func destination(_ url: String, files: DeveloperSourceFiles) async throws -> SourceEditDestination {
        let until = ContinuousClock.now + .seconds(3)
        while SourceEditDestination.resolve(url, page: nil, in: files) == nil && .now < until {
            try await Task.sleep(for: .milliseconds(5))
        }
        return try XCTUnwrap(SourceEditDestination.resolve(url, page: nil, in: files))
    }
}
