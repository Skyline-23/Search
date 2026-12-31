import Combine
import TransientPreferences
import WebKit
import XCTest
@testable import Search

@MainActor
final class TestWebsiteStores {
    private var created = Set<UUID>()
    private var allocated = Set<UUID>()

    /// Use an exact identifier only for a profile just created by this test.
    /// Never reuse (or remove) an arbitrary identifier from a saved row.
    func reserve(_ id: UUID) { allocated.insert(id) }

    func create(_ requested: UUID? = nil) -> WKWebsiteDataStore {
        let id = requested.flatMap { allocated.contains($0) ? $0 : nil } ?? UUID()
        created.insert(id)
        return WKWebsiteDataStore(forIdentifier: id)
    }

    /// Releasing the last view or finishing a cookie read can precede
    /// WebKit retiring its network session and files. Retry only the IDs
    /// this owner created and report an error if any cannot be removed.
    func removeAll() async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !created.isEmpty {
            var failure: Error?
            for id in created {
                do {
                    try await WKWebsiteDataStore.remove(forIdentifier: id)
                    created.remove(id)
                } catch {
                    failure = error
                }
            }
            if let failure {
                guard .now < deadline else { throw failure }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}

enum TestProfiles {
    case memory
    case files
    case pages(TestWebsiteStores)

    @MainActor
    func make(library: TestLibrary, deletion: (any ProfileDeleting)?) -> ProfileDirectory {
        switch self {
        case .memory:
            return ProfileFixture([.first()], library: library).make(deletion: deletion)
        case .pages(let stores):
            return ProfileFixture([.first()], library: library, stores: stores).make(deletion: deletion)
        case .files:
            precondition(Store.testing)
            let fixture = ProfileFixture([.first()], library: library)
            let files = ProfileFiles(folder: library.folder, backups: library.backups)
            let libraries = DiskLibraries(backups: library.backups, writer: library.writer,
                                          settings: library.settings)
            return ProfileDirectory(websites: WebsiteStores(data: fixture),
                                    libraries: ProfileLibraries(files: libraries),
                                    storage: DiskProfiles(files: files, settings: library.settings),
                                    deletion: deletion ?? fixture)
        }
    }
}

/// Use real WebKit identities without opening the user's persistent stores.
@MainActor
final class ProfileFixture: WebsiteDataAccess, LibraryFiles, ProfileStorage, SpaceStorage, ProfileDeleting {
    let library: TestLibrary
    private let stores: TestWebsiteStores?
    let personal: WKWebsiteDataStore
    var settings: UserDefaults
    var saved: [Space]
    var profiles: [Profile] = [.personal]
    var erased = [UUID]()
    var wiped = [UUID]()
    var removed = [String]()
    var announcements = [[Space]]()
    var acceptsSave = true

    convenience init(_ spaces: [Space], settings: UserDefaults = MemoryDefaults(),
                     personal: WKWebsiteDataStore? = nil, stores: TestWebsiteStores? = nil) {
        let folder = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.init(spaces, library: TestLibrary(in: folder, settings: settings), personal: personal, stores: stores)
    }

    init(_ spaces: [Space], library: TestLibrary, personal: WKWebsiteDataStore? = nil, stores: TestWebsiteStores? = nil) {
        self.library = library
        self.stores = stores
        self.personal = personal ?? stores?.create() ?? .nonPersistent()
        saved = spaces
        self.settings = library.settings
    }

    func create(_ id: UUID) -> WKWebsiteDataStore { stores?.create(id) ?? .nonPersistent() }
    func attach(_ store: WKWebsiteDataStore, profile: UUID) {}
    func isPersonal(_ id: UUID) -> Bool { personal.identifier == id }
    func wipe(_ store: WKWebsiteDataStore, id: UUID) { wiped.append(id) }
    func sweep() {}
    func erase(_ store: WKWebsiteDataStore?, id: UUID) { erased.append(id) }
    func openHistory(_ file: String, removedPages: PassthroughSubject<URL, Never>) -> History {
        History(file: library.folder.appendingPathComponent(file), writer: library.writer,
                reader: TestHistoryInput.bytes(nil), removedPages: removedPages)
    }
    func openBookmarks(_ file: String, changes: PassthroughSubject<Bookmarks, Never>) -> Bookmarks {
        library.bookmarks(file, changes: changes)
    }
    func remove(_ file: String) { removed.append(file) }

    private var receipt: AnyCancellable?
    var reads = 0
    func loadProfiles() -> [Profile] { profiles }
    func saveProfiles(_ profiles: [Profile]) { self.profiles = profiles }
    func loadLayout() -> SpaceLayout {
        reads += 1
        return SpaceLayout(saved: saved, profiles: profiles, moved: true)
    }

    func saveSpaces(_ spaces: [Space]) -> Bool {
        guard acceptsSave else { return false }
        saved = spaces
        return true
    }

    func remove(_ id: UUID) { XCTFail("Unexpected profile removal") }

    func make(deletion: (any ProfileDeleting)? = nil) -> ProfileDirectory {
        let directory = ProfileDirectory(websites: WebsiteStores(data: self), libraries: ProfileLibraries(files: self),
                                         storage: self, deletion: deletion ?? self)
        receipt = directory.changes.sink { [weak self] in self?.announcements.append($0) }
        return directory
    }
}

@MainActor
final class TestPinFiles: PinFiles {
    var archive: Pins.Archive? = .init()
    var folders: [UUID: [PinFolder]] = [:]
    var oldPins: [UUID: [PinDef]] = [:]
    private(set) var reads = 0
    private(set) var writes = 0
    private(set) var migrations = 0
    private(set) var folderReads = 0

    func read() -> Pins.Archive? { reads += 1; return archive }
    func write(_ value: Pins.Archive) { writes += 1; archive = value }
    func legacy() -> [UUID: [PinDef]] { migrations += 1; return oldPins }
    func readFolders() -> [UUID: [PinFolder]] { folderReads += 1; return folders }
    func writeFolders(_ folders: [UUID: [PinFolder]]) { self.folders = folders }
}

extension PinLibrary {
    /// Each registry owns its pins, folder order and delivery of changes.
    static var isolated: PinLibrary {
        PinLibrary(files: TestPinFiles())
    }
}

@MainActor
final class TestPermissions: PreferencePermissions {
    typealias Permission = PreferenceEnvironment.Permission

    var approved: Set<Permission> = []
    private(set) var reads: [Permission] = []
    private(set) var choices: [(permission: Permission, on: Bool)] = []

    func permitted(_ permission: Permission) -> Bool {
        reads.append(permission)
        return approved.contains(permission)
    }

    func authorize(_ permission: Permission, _ on: Bool) {
        choices.append((permission, on))
        if on { approved.insert(permission) } else { approved.remove(permission) }
    }
}

private struct TestProfileCount: ProfileCounting {
    let profiles: Profiles
    var several: Bool { profiles.several }
}

@MainActor
private final class TestSubstitutions: TextSubstituting {
    private var enabled: Set<Substitution> = []

    func isOn(_ kind: Substitution, in web: WKWebView?) -> Bool { enabled.contains(kind) }
    func toggle(_ kind: Substitution, in web: WKWebView?) {
        if !enabled.insert(kind).inserted { enabled.remove(kind) }
    }
    func showPanel() { XCTFail("A settings test must not open the Mac spelling panel") }
}

struct TestPreferenceSystem: PreferenceSystem {
    let substitutions: any TextSubstituting = TestSubstitutions()
    let root: URL
    var titleBarDoubleClick: String?
    var darkAppearance = false
    var canKeepCards = true
    var entitledToPasskeys = false
    var spellingCorrection = false
    var inlinePredictions = true

    func downloads(_ saved: String?) -> URL {
        root.appendingPathComponent("Downloads", isDirectory: true)
    }
}

extension PreferenceEnvironment {
    /// No changes to AppKit, the Keychain or a running application's pages.
    static var isolated: Self {
        isolated(in: TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true))
    }

    static func isolated(in folder: URL, profiles: Profiles? = nil, testing: Bool = true) -> Self {
        Self(homeImages: HomeImages(folder: folder.appendingPathComponent("Theme", isDirectory: true)),
             motion: Motion.Fixed(reduceMotion: false, conservePower: false),
             testing: testing, ranBefore: false, permissions: TestPermissions(),
             system: TestPreferenceSystem(root: folder), profiles: profiles.map(TestProfileCount.init))
    }
}

extension XCTestCase {
    /// Register this before creating any windows that use the stores.
    /// XCTest closes those windows first, even if the test throws.
    @MainActor
    func isolatedWebsiteStores() -> TestWebsiteStores {
        let stores = TestWebsiteStores()
        addTeardownBlock { @MainActor in try await stores.removeAll() }
        return stores
    }

    @MainActor
    func isolatedSettings() -> UserDefaults {
        MemoryDefaults()
    }

    /// Settings-only tests need neither a registry nor its platform adapters.
    @MainActor
    func isolatedPreferences(store: UserDefaults? = nil,
                             environment: PreferenceEnvironment? = nil) -> Preferences {
        TestWorld.enter()
        let folder = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return Preferences(store: store ?? isolatedSettings(), environment: environment ?? .isolated(in: folder))
    }
}

/// Use identical trees in the preparation and publication probes.
func benchmarkBookmarks(pageCount: Int) throws -> [Bookmark] {
    precondition(pageCount.isMultiple(of: 40))
    return try (0..<40).map { folder in
        let pages = try (0..<(pageCount / 40)).map { i in
            let url = try XCTUnwrap(URL(string: "https://example.test/articles/reading-list/\(folder)/\(i)?view=expanded"))
            return Bookmark.site("A page in a reading list \(folder)-\(i)", url)
        }
        return Bookmark.folder("Folder \(folder)", pages)
    }
}

/// Run real profile retirement against the fixture's windows and stores.
/// System integrations and on-disk backups are outside this graph.
@MainActor
final class TestProfileDeletion: ProfileDeleting, ProfileCleanup {
    weak var windows: Browsers?
    var includeBackups = false

    func remove(_ id: UUID) {
        guard let windows else { return XCTFail("Profile removal lost its test registry") }
        ProfileRemoval(windows: windows, cleanup: self).remove(id)
    }

    func discardPanels() { windows?.pageServices.panels.forgetKept() }
    func eraseSpace(_ id: UUID) {
        windows?.sessions.erase(id, .forGood)
        windows?.twins.forget(id)
    }
    func eraseBackups(_ spaces: [UUID]) {
        if includeBackups { windows?.journals.backups.forget(spaces: spaces) }
    }
    func eraseExtensions(_ profile: UUID) {
        if #available(macOS 15.4, *) { windows?.pageServices.extensions.forget(profile) }
    }
    func forgetSignIns(_ profile: UUID) { windows?.pageServices.sessions.sharing.forget(profile: profile) }
    func eraseClosedTabs(_ profile: UUID) {
        windows?.journals.forgetArchive(profile: profile)
        windows?.journals.closed.forget(profileID: profile)
    }
}
