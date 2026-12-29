import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class TestWebsiteStores {
    private(set) var created = Set<UUID>()
    private var allocated = Set<UUID>()

    /// Use an exact identifier only for a profile just created by this test.
    /// Never reuse (or remove) an arbitrary identifier from a saved row.
    func reserve(_ id: UUID) { allocated.insert(id) }

    func create(_ requested: UUID? = nil) -> WKWebsiteDataStore {
        let id = requested.flatMap { allocated.contains($0) ? $0 : nil } ?? UUID()
        created.insert(id)
        return WKWebsiteDataStore(forIdentifier: id)
    }
}

enum TestProfiles {
    case memory
    case files
    case pages(TestWebsiteStores)

    @MainActor
    func make(settings: UserDefaults, folder: URL, writer: FileWriter, deletion: (any ProfileDeleting)?) -> ProfileDirectory {
        switch self {
        case .memory:
            return ProfileFixture([.first()], settings: settings).make(deletion: deletion)
        case .pages(let stores):
            return ProfileFixture([.first()], settings: settings, stores: stores).make(deletion: deletion)
        case .files:
            precondition(Store.testing)
            let fixture = ProfileFixture([.first()], settings: settings)
            let libraries = DiskLibraries(folder: folder, writer: writer, settings: settings, changes: NotificationCenter())
            return ProfileDirectory(websites: WebsiteStores(data: fixture),
                                    libraries: ProfileLibraries(files: libraries),
                                    storage: DiskProfiles(files: ProfileFiles(folder: Store.folder, backups: ProfileArchives()),
                                                          settings: settings),
                                    deletion: deletion ?? fixture)
        }
    }
}

/// Use real WebKit identities without opening the user's persistent stores.
@MainActor
final class ProfileFixture: WebsiteDataAccess, LibraryFiles, ProfileStorage, SpaceStorage, ProfileDeleting {
    let prefix = UUID().uuidString
    private let writer = FileWriter(backups: nil)
    private let bookmarkChanges = NotificationCenter()
    private lazy var folder = TestWorld.home.appendingPathComponent(prefix, isDirectory: true)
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

    init(_ spaces: [Space], settings: UserDefaults = UserDefaults(suiteName: UUID().uuidString)!,
         personal: WKWebsiteDataStore? = nil, stores: TestWebsiteStores? = nil) {
        self.stores = stores
        self.personal = personal ?? stores?.create() ?? .nonPersistent()
        saved = spaces
        self.settings = settings
    }

    func create(_ id: UUID) -> WKWebsiteDataStore { stores?.create(id) ?? .nonPersistent() }
    func attach(_ store: WKWebsiteDataStore, profile: UUID) {}
    func isPersonal(_ id: UUID) -> Bool { personal.identifier == id }
    func wipe(_ store: WKWebsiteDataStore, id: UUID) { wiped.append(id) }
    func sweep() {}
    func erase(_ store: WKWebsiteDataStore?, id: UUID) { erased.append(id) }
    func openHistory(_ file: String, removedPages: PassthroughSubject<URL, Never>) -> History {
        History(file: folder.appendingPathComponent(file), writer: writer, reader: TestHistoryInput.bytes(nil),
                removedPages: removedPages)
    }
    func openBookmarks(_ file: String) -> Bookmarks {
        Bookmarks(file: folder.appendingPathComponent(file), writer: writer,
                  settings: settings, changes: bookmarkChanges)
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
        PinLibrary(files: TestPinFiles(), changes: NotificationCenter())
    }
}

extension PreferenceEnvironment {
    /// No changes to AppKit, the Keychain or a running application's pages.
    static var isolated: Self { isolated(in: TestWorld.home) }

    static func isolated(in folder: URL, profiles: Profiles? = nil, testing: Bool = true) -> Self {
        Self(testing: testing, ranBefore: false, permitted: { _ in false }, authorize: { _, _ in },
             forgetAgents: {},
             downloads: { _ in folder.appendingPathComponent("Downloads", isDirectory: true) },
             darkAppearance: { false }, multipleProfiles: { profiles?.several ?? false }, canKeepCards: { true },
             entitledToPasskeys: { false },
             spellingCorrection: { false }, inlinePredictions: { true })
    }
}

extension XCTestCase {
    @MainActor
    func isolatedSettings() -> UserDefaults {
        let domain = "fixture-\(UUID().uuidString)"
        let store = UserDefaults(suiteName: domain)!
        addTeardownBlock { @MainActor in store.removePersistentDomain(forName: domain) }
        return store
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
        if includeBackups { Backups.forget(spaces: spaces) }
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
