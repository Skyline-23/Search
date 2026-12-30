import FolderSync
import Foundation
import XCTest
@testable import Search

/// Park a completed plan before the main actor sees it. Tests perform
/// the conflicting operation only after preparation has finished.
private actor HeldFolderPlan: FolderPreparing {
    let scope: String
    private var paused: CheckedContinuation<Void, Never>?
    private var released = false

    init(_ scope: String) { self.scope = scope }

    func prepare(_ input: FolderPass) async -> FolderPass.Plan {
        let plan = input.prepare()
        if input.scope == scope, !released {
            await withCheckedContinuation { paused = $0 }
        }
        return plan
    }

    func wait() async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + .seconds(5)
        while paused == nil, clock.now < end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return paused != nil
    }

    func resume() {
        released = true
        paused?.resume()
        paused = nil
    }
}

@MainActor
final class FolderPassTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func withPass(in windows: Browsers, profile: UUID? = nil,
                          edit: (Sync, URL) -> Void, verify: (Sync, URL, FolderFiles) async throws -> Void) async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let local = root.appendingPathComponent("Local", isDirectory: true)
        let share = root.appendingPathComponent("Shared", isDirectory: true)
        let other = root.appendingPathComponent("Other", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: other, withIntermediateDirectories: true)
        let library = SyncLibrary(windows: windows, preferences: windows.preferences, directory: windows.directory)
        let scope = profile.map(Sync.scope) ?? "app"
        let gate = HeldFolderPlan(scope)
        let env = SyncEnvironment.isolated(root: local)
        let sync = Sync(library: library, root: local, computer: env.computer, worker: gate,
                        notifications: env.notifications, ticks: env.ticks)
        let files = FolderFiles(root: share.appendingPathComponent(Sync.inside, isDirectory: true),
                                stateURL: local.appendingPathComponent("sync-\(scope).json"),
                                scope: scope, device: sync.device)
        try fileManager.createDirectory(at: files.folder, withIntermediateDirectories: true)
        let peer = files.folder.appendingPathComponent("peer.json")
        let setting = "set:search.custom"
        let key = profile == nil ? setting : SyncItems.spacesOrder
        let incoming = SyncEntry(v: profile == nil ? "\"peer\"" : "[]", t: 10, d: "peer")
        let remote = SyncFile(format: SyncMerge.format, device: "peer", name: "Other", scope: scope,
                              written: 10, items: [key: incoming])
        let data = try XCTUnwrap(SyncMerge.encode(remote))
        try data.write(to: peer)
        sync.turnOn(share)
        defer { sync.turnOff() }
        let operation = try XCTUnwrap(sync.pass())
        let waiting = await gate.wait()
        XCTAssertTrue(waiting)
        XCTAssertNil(sync.pass(), "A second pass must not overlap the first")
        edit(sync, other)
        await gate.resume()
        await operation.value
        XCTAssertFalse(fileManager.fileExists(atPath: files.stateURL.path))
        XCTAssertFalse(fileManager.fileExists(atPath: files.own.path))
        XCTAssertEqual(try Data(contentsOf: peer), data)
        try await verify(sync, other, files)
    }

    func testTurningOffDiscardsBothFilesAndThePreparedPreferenceChange() async throws {
        let app = isolatedWindows()
        let before = app.preferences.customEngine
        try await withPass(in: app) { sync, _ in
            sync.turnOff()
        } verify: { sync, _, _ in
            XCTAssertFalse(sync.on)
            XCTAssertNil(sync.lastSynced)
            XCTAssertEqual(app.preferences.customEngine, before)
        }
    }

    func testMovingFoldersKeepsOnlyTheNewDestinationActive() async throws {
        let app = isolatedWindows()
        let before = app.preferences.customEngine
        try await withPass(in: app) { sync, other in
            sync.turnOn(other)
        } verify: { sync, other, _ in
            XCTAssertEqual(sync.folder, other)
            XCTAssertNil(sync.lastSynced)
            XCTAssertEqual(app.preferences.customEngine, before)
            let next = try XCTUnwrap(sync.pass())
            await next.value
            XCTAssertNotNil(sync.lastSynced)
            let own = other.appendingPathComponent(Sync.inside + "/app/" + sync.device + ".json")
            let data = try Data(contentsOf: own)
            XCTAssertEqual(SyncMerge.decode(data, scope: "app")?.device, sync.device)
        }
    }

    func testRejoiningTheSameFolderNeedsANewPassToAcceptThePeer() async throws {
        let app = isolatedWindows()
        let before = app.preferences.customEngine
        try await withPass(in: app) { sync, _ in
            guard let url = sync.folder else { return XCTFail("Missing shared folder") }
            sync.turnOff()
            sync.turnOn(url)
        } verify: { sync, _, files in
            XCTAssertNil(sync.lastSynced)
            XCTAssertEqual(app.preferences.customEngine, before)
            let next = try XCTUnwrap(sync.pass())
            await next.value
            XCTAssertNotNil(sync.lastSynced)
            XCTAssertEqual(app.preferences.customEngine, "peer")
            let agreement = try JSONDecoder().decode([String: SyncEntry].self, from: Data(contentsOf: files.stateURL))
            let own = try XCTUnwrap(SyncMerge.decode(Data(contentsOf: files.own), scope: "app"))
            XCTAssertEqual(agreement, own.items)
            XCTAssertEqual(agreement["set:search.custom"]?.d, "peer")
        }
    }

    func testEditingTheSameSettingDiscardsTheStalePlan() async throws {
        let app = isolatedWindows()
        try await withPass(in: app) { _, _ in
            app.preferences.customEngine = "https://local.example/search?q=%s"
        } verify: { sync, _, _ in
            XCTAssertNil(sync.lastSynced)
            XCTAssertEqual(app.preferences.customEngine, "https://local.example/search?q=%s")
        }
    }

    func testDeletingAProfileCannotBringItBackOrAdoptItsContentsIntoPersonal() async throws {
        let app = isolatedWindows()
        let work = app.directory.profiles.add(named: "Work")
        let personal = app.directory.spaces(of: Profile.personalID)
        try await withPass(in: app, profile: work.id) { _, _ in
            app.directory.profiles.delete(work.id)
        } verify: { _, _, _ in
            XCTAssertFalse(app.directory.profiles.list.contains { $0.id == work.id })
            XCTAssertEqual(app.directory.spaces(of: Profile.personalID), personal)
        }
    }

    func testAnEditToPinsWhileMergingLeavesLocalRowsAndPeerFilesIntact() async throws {
        let app = isolatedWindows()
        let pin = PinDef(id: UUID(), letter: "A", home: "https://example.test", title: "Local", name: nil)
        app.directory.save([.first()], profile: Profile.personalID)
        try await withPass(in: app, profile: Profile.personalID) { _, _ in
            app.pins.adopt([Space.firstID: [pin]], in: [Space.firstID], shared: [], profile: Profile.personalID)
        } verify: { sync, _, _ in
            XCTAssertNil(sync.lastSynced)
            XCTAssertEqual(app.pins.defs(Space.firstID), [pin])
        }
    }

    func testReplacingAScopeFollowsSubsequentChangesAtTheSamePathWithoutPolling() async throws {
        let app = isolatedWindows()
        let sync = app.synchronization.folder
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent(Sync.inside + "/app", isDirectory: true)
        let retired = root.appendingPathComponent("retired", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        sync.turnOn(root)
        defer { if sync.folder != nil { sync.turnOff() } }
        let initial = try XCTUnwrap(sync.pass())
        await initial.value
        XCTAssertNil(sync.problem)
        let own = folder.appendingPathComponent(sync.device + ".json")
        let peer = folder.appendingPathComponent("peer.json")
        try files.moveItem(at: folder, to: retired)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        // Preserve this Mac's file, so neither pass has to write it again.
        // There are no polling ticks in the isolated environment.
        try files.copyItem(at: retired.appendingPathComponent(own.lastPathComponent), to: own)
        for name in ["First", "Renamed"] {
            let remote = SyncFile(format: SyncMerge.format, device: "peer", name: name,
                                  scope: "app", written: 1, items: [:])
            try XCTUnwrap(SyncMerge.encode(remote)).write(to: peer, options: .atomic)
            let end = ContinuousClock.now + .seconds(6)
            while sync.others != [name], ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(sync.others, [name])
        }
        sync.turnOff()
        XCTAssertFalse(files.fileExists(atPath: own.path))
        XCTAssertTrue(files.fileExists(atPath: peer.path))
        XCTAssertTrue(files.fileExists(atPath: retired.appendingPathComponent(own.lastPathComponent).path))
    }

    func testAnUnavailableDriveDoesNotBecomeAnEmptyReplica() async throws {
        let app = isolatedWindows()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = app.synchronization.folder
        folder.turnOn(root)
        defer { folder.turnOff() }
        let task = try XCTUnwrap(folder.pass())
        await task.value
        XCTAssertNil(folder.lastSynced)
        XCTAssertNotNil(folder.problem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}
