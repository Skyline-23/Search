import XCTest
@testable import DevToolsFull

@MainActor
private final class PausedWorkspace: WorkspaceIndexing {
    private(set) var requests: [WorkspaceScan] = []
    private var pending: [Int: CheckedContinuation<WorkspaceIndex, Never>] = [:]
    private(set) var finished = Set<Int>()

    func read(_ request: WorkspaceScan) async -> WorkspaceIndex {
        let number = requests.count
        requests.append(request)
        let index = await withCheckedContinuation { pending[number] = $0 }
        finished.insert(number)
        return index
    }

    func complete(_ number: Int, path: String) {
        let name = (path as NSString).lastPathComponent
        let result = WorkspaceIndex(files: [path], byName: [name: [path]])
        pending.removeValue(forKey: number)?.resume(returning: result)
    }

    func finish() {
        for key in Array(pending.keys) { complete(key, path: "end.js") }
    }
}

@MainActor
final class WorkspaceIndexTests: XCTestCase {
    private let origin = "https://example.test"
    private let url = "https://example.test/assets/file.js"
    private let root = URL(fileURLWithPath: "/example", isDirectory: true)

    private func workspace(_ reader: any WorkspaceIndexing) -> DeveloperWorkspace {
        DeveloperWorkspace(defaults: DevMemoryDefaults(), inspection: DeveloperInspection(),
                           picker: InspectorTestFolders(), reader: reader)
    }

    private func until(_ ready: () -> Bool, line: UInt = #line) async throws {
        let until = ContinuousClock.now + .seconds(3)
        while !ready() && .now < until { try await Task.sleep(for: .milliseconds(3)) }
        try Task.checkCancellation()
        XCTAssertTrue(ready(), line: line)
    }

    func testNewestScanWinsAndAnUnlinkedFolderStaysGone() async throws {
        let reader = PausedWorkspace()
        defer { reader.finish() }
        let workspace = workspace(reader)
        workspace.add(root, origin: origin)
        let folder = try XCTUnwrap(workspace.folders.first)
        XCTAssertTrue(workspace.isIndexing(folder))
        try await until { reader.requests.count == 1 }
        workspace.exclude("old", in: folder)
        try await until { reader.requests.count == 2 }
        XCTAssertEqual(reader.requests.map(\.excluding), [[], ["old"]])
        reader.complete(1, path: "assets/file.js")
        try await until { !workspace.isIndexing(folder) }
        reader.complete(0, path: "old/file.js")
        try await until { reader.finished.contains(0) }
        XCTAssertEqual(workspace.files(in: folder), ["assets/file.js"])
        XCTAssertEqual(workspace.mapping(for: url, page: nil)?.path, "assets/file.js")
        workspace.rescan()
        try await until { reader.requests.count == 3 }
        workspace.remove(folder)
        reader.complete(2, path: "returned/file.js")
        try await until { reader.finished.contains(2) }
        XCTAssertNil(workspace.mapping(for: url, page: nil))
        XCTAssertTrue(workspace.files(in: folder).isEmpty)
        XCTAssertFalse(workspace.isIndexing(folder))
    }

    func testFasterSecondFolderDoesNotDisplaceTheFirstMatch() async throws {
        let reader = PausedWorkspace()
        defer { reader.finish() }
        let workspace = workspace(reader)
        workspace.add(root, origin: origin)
        try await until { reader.requests.count == 1 }
        workspace.add(root.appendingPathComponent("other"), origin: origin)
        try await until { reader.requests.count == 2 }
        let first = try XCTUnwrap(workspace.folders.first)
        let next = try XCTUnwrap(workspace.folders.last)
        reader.complete(1, path: "file.js")
        try await until { !workspace.isIndexing(next) }
        XCTAssertNil(workspace.mapping(for: url, page: nil))
        reader.complete(0, path: "first/file.js")
        try await until { !workspace.isIndexing(first) }
        XCTAssertEqual(workspace.mapping(for: url, page: nil)?.folder, first)
        workspace.remove(first)
        XCTAssertEqual(workspace.mapping(for: url, page: nil)?.folder, next)
    }

    func testClosingWorkspaceReleasesItDuringPendingIO() async throws {
        let reader = PausedWorkspace()
        defer { reader.finish() }
        var owner: DeveloperWorkspace? = workspace(reader)
        owner?.add(root, origin: origin)
        try await until { reader.requests.count == 1 }
        weak var pending: DeveloperWorkspace?
        pending = owner
        XCTAssertNotNil(pending)
        owner = nil
        XCTAssertNil(pending)
        reader.complete(0, path: "file.js")
        try await until { reader.finished.contains(0) }
    }

    func testDiskTraversalRespectsPatternAndDirectoryExclusions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        for path in ["js/file.js", "assets/file.js", "js/skip.map", "unused/file.js", ".git/config", ".hidden"] {
            try DeveloperLocalOverrides.writeText(path, to: directory.appendingPathComponent(path))
        }
        let reader = WorkspaceReader()
        let index = await reader.read(WorkspaceScan(folder: directory, pattern: #"\.map$"#, excluding: ["unused"]))
        XCTAssertEqual(index.files.sorted(), ["assets/file.js", "js/file.js"])
        XCTAssertEqual(index.byName["file.js"]?.sorted(), index.files.sorted())
        let workspace = workspace(reader)
        workspace.add(directory, origin: origin)
        let folder = try XCTUnwrap(workspace.folders.first)
        try await until { !workspace.isIndexing(folder) }
        XCTAssertEqual(workspace.mapping(for: url, page: nil)?.path, "assets/file.js")
        workspace.exclude("assets", in: folder)
        XCTAssertNil(workspace.mapping(for: url, page: nil))
        try await until { !workspace.isIndexing(folder) }
        XCTAssertEqual(workspace.mapping(for: url, page: nil)?.path, "js/file.js")
        workspace.remove(folder)
        workspace.exclude("js", in: folder)
        XCTAssertThrowsError(try workspace.createFile(in: "js", of: folder))
        XCTAssertThrowsError(try workspace.rename("js/file.js", in: folder, to: "renamed.js"))
        XCTAssertThrowsError(try workspace.delete("js/file.js", in: folder))
        XCTAssertFalse(workspace.isIndexing(folder))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("js").path).sorted(),
                       ["file.js", "skip.map"])
    }
}
