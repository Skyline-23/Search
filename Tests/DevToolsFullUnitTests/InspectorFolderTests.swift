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
        let store = DeveloperLocalOverrides(defaults: DevMemoryDefaults(), picker: picker)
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
        let store = DeveloperLocalOverrides(defaults: DevMemoryDefaults(), picker: picker)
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
}
