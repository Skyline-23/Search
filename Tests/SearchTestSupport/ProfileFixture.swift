import Combine
import WebKit
import XCTest
@testable import Search

/// Use real WebKit identities without opening the user's persistent stores.
@MainActor
final class ProfileFixture: WebsiteDataAccess, LibraryFiles, ProfileStorage, SpaceStorage, ProfileDeleting {
    let prefix = UUID().uuidString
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
         personal: WKWebsiteDataStore? = nil) {
        self.personal = personal ?? .nonPersistent()
        saved = spaces
        self.settings = settings
    }

    func create(_ id: UUID) -> WKWebsiteDataStore { .nonPersistent() }
    func attach(_ store: WKWebsiteDataStore, profile: UUID) {}
    func isPersonal(_ id: UUID) -> Bool { personal.identifier == id }
    func wipe(_ store: WKWebsiteDataStore, id: UUID) { wiped.append(id) }
    func erase(_ store: WKWebsiteDataStore?, id: UUID) { erased.append(id) }
    func openHistory(_ file: String) -> History { History(file: prefix + file, read: { _ in nil }) }
    func openBookmarks(_ file: String) -> Bookmarks { Bookmarks(file: prefix + file, settings: settings, changes: NotificationCenter()) }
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

extension PinLibrary {
    /// Each registry owns its pins, folder order and delivery of changes.
    static var isolated: PinLibrary {
        PinLibrary(files: PinFiles(read: { .init() }, write: { _ in }, legacy: { [:] },
                                   readFolders: { [:] }, writeFolders: { _ in }),
                   changes: NotificationCenter())
    }
}

extension PreferenceEnvironment {
    /// No changes to AppKit, the Keychain or a running application's pages.
    static var isolated: Self { isolated(in: TestWorld.home) }

    static func isolated(in folder: URL) -> Self {
        Self(testing: true, ranBefore: false, permitted: { _ in false }, authorize: { _, _ in },
             forgetAgents: {},
             downloads: { _ in folder.appendingPathComponent("Downloads", isDirectory: true) },
             darkAppearance: { false }, multipleProfiles: { false }, entitledToPasskeys: { false },
             spellingCorrection: { false }, inlinePredictions: { true }, apply: { _ in })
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

    func remove(_ id: UUID) {
        guard let windows else { return XCTFail("Profile removal lost its test registry") }
        ProfileRemoval(windows: windows, cleanup: self).remove(id)
    }

    func discardPanels() { windows?.all.first?.windowTools.panels().forgetKept() }
    func eraseSpace(_ id: UUID) {}
    func eraseBackups(_ spaces: [UUID]) {}
    func eraseExtensions(_ profile: UUID) {}
    func forgetSignIns(_ profile: UUID) {}
    func eraseClosedTabs(_ profile: UUID) {}
}
