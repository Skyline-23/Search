import AppKit
import Combine
import FolderSync

// Sync Macs through a folder (once "Sync with your other Macs"): a folder you choose.
//
// THE DECISION (17 Nov 2026): a folder, not iCloud's own APIs.
//   - CloudKit and NSUbiquitousKeyValueStore need an iCloud container and
//     the com.apple.developer.icloud-* / ubiquity-kvstore entitlements, tied
//     to a provisioning profile. Search.entitlements has none of them (only
//     camera, microphone, location and contacts); Search.passkeys.entitlements
//     adds only the web-browser passkey entitlement and its identifiers; and
//     build.sh signs a Developer ID build with one or the other. Taking that
//     route means a new Apple container, a new profile in every build and a
//     dependency on Apple's servers for a browser that has none of its own.
//   - The app is not sandboxed (no com.apple.security.app-sandbox), so a
//     folder chosen in an open panel is simply a path: no security-scoped
//     bookmark to keep.
//   So: Search writes small files into a folder the user picks — in iCloud
//   Drive, Dropbox, a shared disk — and whatever moves that folder between
//   Macs does the rest. No account, no server, nothing of ours in between.
//
// Off unless turned on (Settings › General › Sync and other devices ›
// Sync Macs through a folder; "Sync with your other Macs" until 1.0.20).
//
// In the folder, "Search Sync/<scope>/<device>.json": one file per Mac per
// scope, written only by that Mac, so two Macs never write the same file.
// The scopes: "app" for the settings below, and "profile-<id>" for each
// profile's spaces, pins and bookmarks — a profile's never mixes with
// another's. Each file is the whole merged view as that Mac last had it,
// item by item with stamps and tombstones (see SyncMerge.swift for the
// rules and the format).
//
// What syncs: spaces (name, colour or gradient, icon, order, and whether a
// space has sign-ins of its own — never the sign-ins themselves, its cookies,
// tabs or downloads folder), pins (each space's and the ones every space shows,
// their letter, name, page and order, and the folder among the pinned rows
// each is in), each space's pin folders (name, which one holds which, a live
// folder's feed; whether one is folded and a live folder's posts stay on
// each Mac), bookmarks, and the settings listed in FolderSetting. What never does: history, passwords, cookies and site data,
// open tabs that aren't pinned, tab groups (they hold open tabs), private
// windows, extensions, the downloads folder, window sizes.
//
// Profiles: Personal is the same profile on every Mac. Another profile syncs
// with the profile of the same id on another Mac; one made separately on each
// Mac has a different id and stays apart (making them across Macs is still
// to come).
//
// A pass runs a moment after anything synced changes here, when a file in
// the folder changes, every half minute, and when Search comes forward. It
// reads a handful of small files and writes this Mac's only if it changed.

@MainActor
final class Sync: ObservableObject {
    /// The folder chosen; nil while sync is off.
    @Published private(set) var folder: URL?
    @Published private(set) var lastSynced: Date?
    /// Why the last pass couldn't run, for Settings.
    @Published private(set) var problem: String?
    /// The other Macs whose files were read, by name.
    @Published private(set) var others: [String] = []

    var on: Bool { folder != nil }

    nonisolated static let folderKey = "sync.folder"
    nonisolated static let deviceKey = "sync.device"
    /// ThisMac.fingerprint of the Mac that made sync.device.
    nonisolated static let deviceMacKey = "sync.device.mac"
    /// The folder Search makes inside the one chosen.
    nonisolated static let inside = "Search Sync"

    /// This Mac's id in the folder: made once, kept with the settings, so
    /// each test world (SEARCH_PROBE=<name>) is a Mac of its own.
    let device: String
    private let registry: SyncLibrary
    private let defaults: UserDefaults

    /// This Mac's id, made once. Settings copied from another Mac
    /// (Migration Assistant) carry that Mac's: both would write the same
    /// file in the folder, so this one makes its own (ICloudLedger.claimed).
    nonisolated static func device(in defaults: UserDefaults, mac: String?) -> String {
        let keptMac = defaults.string(forKey: deviceMacKey)
        if let kept = defaults.string(forKey: deviceKey), !kept.isEmpty, keptMac == nil || mac == nil || keptMac == mac {
            if keptMac == nil, let mac { defaults.set(mac, forKey: deviceMacKey) }
            return kept
        }
        let made = UUID().uuidString
        defaults.set(made, forKey: deviceKey)
        if let mac { defaults.set(mac, forKey: deviceMacKey) }
        return made
    }

    private var bag: Set<AnyCancellable> = []
    private let stateDirectory: URL
    private let computer: any SyncComputer
    private let notifications: NotificationCenter
    private let ticks: AnyPublisher<Void, Never>
    private let worker: any FolderPreparing
    private var pending: AnyCancellable?
    private var repeatRequested = false
    private var watchers: [String: DispatchSourceFileSystemObject] = [:]
    private var running = false
    /// Turned on, off or to another folder: a pass still under way when it
    /// changes writes nothing and changes nothing here.
    private var generation = 0

    init(library: SyncLibrary, root: URL, computer: any SyncComputer, worker: any FolderPreparing,
         notifications: NotificationCenter, ticks: AnyPublisher<Void, Never>) {
        registry = library
        defaults = library.preferences.store
        stateDirectory = root
        self.computer = computer
        self.worker = worker
        self.notifications = notifications
        self.ticks = ticks
        device = Sync.device(in: defaults, mac: computer.fingerprint)
    }

    // MARK: - on and off

    /// At launch: carries on if it was on.
    func start() {
        guard folder == nil, let path = defaults.string(forKey: Sync.folderKey), !path.isEmpty else { return }
        folder = URL(fileURLWithPath: path, isDirectory: true)
        begin()
    }

    /// The switch turned on: a folder asked for, then the first pass.
    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Choose a folder your Macs share, in iCloud Drive or Dropbox for example. Turn on sync with the same folder in Search on each Mac."
        panel.prompt = "Sync Here"
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        if FileManager.default.fileExists(atPath: drive.path) { panel.directoryURL = drive }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        turnOn(url)
    }

    func turnOn(_ url: URL) {
        stop()
        // Always as a Mac joining: what it agreed with another folder, or
        // with this one long ago, says nothing about what is there now.
        for scope in scopes { try? FileManager.default.removeItem(at: stateFile(scope)) }
        defaults.set(url.path, forKey: Sync.folderKey)
        folder = url
        begin()
    }

    /// Off: this Mac's files leave the folder and what it had agreed is
    /// forgotten, so turning it on again starts as a Mac joining. What is in
    /// the browser stays as it is.
    func turnOff() {
        if let root {
            for scope in scopes {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(scope).appendingPathComponent(device + ".json"))
            }
        }
        for scope in scopes { try? FileManager.default.removeItem(at: stateFile(scope)) }
        stop()
        defaults.removeObject(forKey: Sync.folderKey)
        folder = nil
        lastSynced = nil
        problem = nil
        others = []
    }

    private func begin() {
        registry.edits.sink { [weak self] in self?.schedule() }.store(in: &bag)
        notifications.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.schedule() }.store(in: &bag)
        ticks.sink { [weak self] in self?.pass() }.store(in: &bag)
        schedule(after: 1)
    }

    private func stop() {
        generation += 1
        repeatRequested = false
        bag.removeAll()
        pending?.cancel()
        pending = nil
        for watcher in watchers.values { watcher.cancel() }
        watchers = [:]
    }

    /// Coalesce changes. A pass awaiting a worker must not swallow the
    /// edit that invalidated its input, or the first pass in a new folder.
    private func schedule(after delay: TimeInterval = 2) {
        guard on else { return }
        guard !running else {
            repeatRequested = true
            return
        }
        pending = Just(())
            .delay(for: .seconds(delay), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.pass() }
    }

    // MARK: - where

    private var root: URL? { folder?.appendingPathComponent(Sync.inside, isDirectory: true) }

    private var scopes: [String] { ["app"] + registry.directory.profiles.list.map { Sync.scope($0.id) } }

    nonisolated static func scope(_ profile: UUID) -> String { "profile-" + profile.uuidString }

    /// What this Mac last agreed with the folder, per scope: in Search's own
    /// folder, never in the shared one.
    private func stateFile(_ scope: String) -> URL { stateDirectory.appendingPathComponent("sync-\(scope).json") }

    // MARK: - a pass

    /// At most one pass per application. A generation belongs to one
    /// choice of folder and one uninterrupted stretch with sync on.
    @discardableResult
    func pass() -> Task<Void, Never>? {
        guard let root, !running else { return nil }
        pending = nil
        running = true
        let started = generation
        let profiles = registry.directory.profiles.list.map(\.id)
        return Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                running = false
                if repeatRequested {
                    repeatRequested = false
                    schedule()
                }
            }
            var seen = Set<String>()
            for id in [nil] + profiles.map(Optional.some) {
                guard generation == started else { return }
                guard active(started, profile: id) else { continue }
                guard let names = await run(profile: id, in: root, started: started) else { return }
                seen.formUnion(names)
            }
            guard generation == started else { return }
            others = seen.sorted()
            problem = nil
            lastSynced = Date()
        }
    }

    private func active(_ started: Int, profile: UUID?) -> Bool {
        Self.carriesOn(started: started, now: generation, profile: profile,
                       profiles: registry.directory.profiles.list.map(\.id))
    }

    /// Whether a pass carries on after waiting on the disk: not once sync was
    /// turned off, on again or to another folder (`now` moved on from
    /// `started`), nor for a profile deleted meanwhile, whose spaces, pins
    /// and bookmarks it would bring back.
    nonisolated static func carriesOn(started: Int, now: Int?, profile: UUID?, profiles: [UUID]) -> Bool {
        guard now == started else { return false }
        guard let profile else { return true }
        return profiles.contains(profile)
    }

    private func snapshot(profile id: UUID?, records: FolderRecords) -> FolderPass.Local {
        if let id {
            return .profile(registry.snapshot(registry.directory.profiles.profile(id)))
        }
        var agreed: [String: String] = [:]
        for setting in FolderSetting.allCases where setting.keepsAgreementUntilChosen {
            agreed[setting.item] = records.state?[setting.item]?.v
        }
        return .settings(SyncSettings.items(registry.preferences, agreed: agreed))
    }

    /// Read first, then capture the rows as late as possible. Revalidate
    /// both the destination and the values after the worker yields. A
    /// stale merge must neither overwrite a local edit nor stamp it as
    /// already published.
    private func run(profile id: UUID?, in root: URL, started: Int) async -> [String]? {
        let scope = id.map(Self.scope) ?? "app"
        let files = FolderFiles(root: root, stateURL: stateFile(scope), scope: scope, device: device)
        let read = await Task.detached(priority: .utility) { files.read() }.value
        guard active(started, profile: id) else { return [] }
        let got: FolderFiles.Read
        switch read {
        case .success(let value): got = value
        case .failure(.detached):
            problem = "The folder isn\u{2019}t there"
            return nil
        case .failure(.unavailable):
            problem = "Search can\u{2019}t write in that folder"
            return nil
        }
        watch(files.folder, scope: scope)
        let local = snapshot(profile: id, records: got.records)
        let request = FolderPass(local: local, records: got.records, scope: scope, device: device,
                                 name: computer.name, now: Date().timeIntervalSince1970)
        let plan = await worker.prepare(request)
        guard active(started, profile: id) else { return [] }
        guard plan.changes != nil || !plan.writes.isEmpty else { return got.names }
        guard local == snapshot(profile: id, records: got.records) else {
            repeatRequested = true
            return nil
        }

        switch (local, plan.changes) {
        case (_, nil): break
        case (.settings, .settings(let live)):
            SyncSettings.apply(live, to: registry.preferences)
        case (.profile(let captured), .profile(let incoming)) where captured.id == incoming.id:
            registry.adopt(incoming, replacing: captured.spaces)
        default:
            assertionFailure("A folder plan must match its source scope")
            return nil
        }

        guard active(started, profile: id) else { return [] }
        guard !plan.writes.isEmpty else { return got.names }
        let receipt = await Task.detached(priority: .utility) { files.write(plan.writes) }.value
        guard active(started, profile: id) else {
            // A later pass cannot start until this one has retired its files.
            await Task.detached(priority: .utility) { files.discard(receipt) }.value
            return []
        }
        if receipt.failed {
            problem = "Search can\u{2019}t write in that folder"
            return nil
        }
        return got.names
    }

    /// A file of another Mac arriving or changing: a pass soon.
    private func watch(_ folder: URL, scope: String) {
        guard watchers[scope] == nil else { return }
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in self?.schedule() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watchers[scope] = source
    }

    // MARK: - status in Settings

    var summary: String {
        guard let folder else { return "" }
        var place = folder.path
        let drive = NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs"
        if place.hasPrefix(drive) { place = "iCloud Drive" + place.dropFirst(drive.count) }
        place = place.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        if let problem { return "\(place): \(problem.lowercased())" }
        guard let lastSynced else { return place }
        let when = RelativeDateTimeFormatter().localizedString(for: lastSynced, relativeTo: Date())
        let with = others.isEmpty ? "no other Mac yet" : others.joined(separator: ", ")
        return "\(place) · \(with) · \(when)"
    }
}
