import Combine
import WebKit

@MainActor
private final class WebKitData: WebsiteDataAccess {
    private let settings: UserDefaults

    private let proxy: BrowserProxy

    init(settings: UserDefaults, proxy: BrowserProxy) {
        self.settings = settings
        self.proxy = proxy
    }

    /// Cookies, sign-ins, caches. WebKit keeps its default store per bundle,
    /// not per folder, so a test run got every site already signed in — and
    /// "sign out of everything" in a test run signed the real browser out.
    /// A test run gets a store of its own, under a fixed name so it persists
    /// between probes the way the real one does. Wiping the test store is
    /// then as safe as wiping its folder.
    private(set) lazy var personal: WKWebsiteDataStore = {
        guard Store.testing, !Store.ownContainer else { return .default() }
        return WKWebsiteDataStore(forIdentifier: Store.probeStore(1))
    }()

    func create(_ id: UUID) -> WKWebsiteDataStore { WKWebsiteDataStore(forIdentifier: id) }

    func attach(_ store: WKWebsiteDataStore, profile: UUID) { proxy.attach(store, profile: profile) }
    func isPersonal(_ id: UUID) -> Bool { Store.testing && !Store.ownContainer && id == Store.probeStore(1) }

    /// Empty a signed-out space as it rejoins its profile. Keep the store
    /// for a future sign-out since WebKit can still hold this one.
    func wipe(_ store: WKWebsiteDataStore, id: UUID) {
        let everything = WKWebsiteDataStore.allWebsiteDataTypes()
        store.removeData(ofTypes: everything, modifiedSince: .distantPast) {}
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            store.removeData(ofTypes: everything, modifiedSince: .distantPast) {}
        }
    }

    /// A store made by identifier, emptied now and removed once WebKit lets
    /// it go: a space's own, or a profile's (see Profiles.delete).
    /// `store`: nil for one never opened this run, removed by its id alone.
    func erase(_ store: WKWebsiteDataStore?, id: UUID) {
        if let store {
            guard store !== personal else { return }
            wipe(store, id: id)
        }
        let pending = Set(settings.stringArray(forKey: "spaces.erasing") ?? []).union([id.uuidString])
        settings.set(pending.sorted(), forKey: "spaces.erasing")
        sweep()
        for delay in [3.0, 15.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.sweep() }
        }
    }

    /// Every store of a deleted space that is still there, tried again.
    func sweep() {
        let pending = settings.stringArray(forKey: "spaces.erasing") ?? []
        guard !pending.isEmpty else { return }
        // WebKit's removal answers on its main run loop, which only its own
        // objects set up: asked first thing in a run — a deleted profile's
        // store never opened, or what the last run left at launch — it
        // crashed the app (EXC_BAD_ACCESS in RunLoop::dispatch). A store
        // kept in memory only sets it up, and writes nothing.
        _ = WKWebsiteDataStore.nonPersistent()
        for text in pending {
            guard let id = UUID(uuidString: text) else { continue }
            Task { @MainActor [settings] in
                do { try await WKWebsiteDataStore.remove(forIdentifier: id) } catch {
                    // Gone already is as good as removed; anything else is
                    // tried again later.
                    let left = await WKWebsiteDataStore.allDataStoreIdentifiers
                    guard !left.contains(id) else { return }
                }
                let now = (settings.stringArray(forKey: "spaces.erasing") ?? []).filter { $0 != text }
                settings.set(now, forKey: "spaces.erasing")
            }
        }
    }
}

@MainActor
struct DiskLibraries: LibraryFiles {
    let folder: URL
    let writer: FileWriter
    let settings: UserDefaults
    let changes: NotificationCenter

    func openHistory(_ file: String, removedPages: PassthroughSubject<URL, Never>) -> History {
        History(file: folder.appendingPathComponent(file), writer: writer, reader: HistoryFile(),
                removedPages: removedPages)
    }
    func openBookmarks(_ file: String) -> Bookmarks {
        Bookmarks(file: folder.appendingPathComponent(file), writer: writer, settings: settings, changes: changes)
    }

    func remove(_ file: String) { writer.remove(folder.appendingPathComponent(file)) }
}

struct ProfileArchives: ProfileFileBackups {
    func restore(_ file: URL, reads: (Data) -> Bool) -> Data? { Store.recover(file, reads: reads) }
    func before(replacing file: URL, bytes: Int) { Backups.before(replacing: file, with: bytes) }
    func wrote(_ file: URL, _ data: Data) { Backups.wrote(file, data) }
}

extension ProfileDirectory {
    static func production(settings: UserDefaults, folder: URL, writer: FileWriter,
                           deletion: any ProfileDeleting, proxy: BrowserProxy) -> ProfileDirectory {
        let files = ProfileFiles(folder: folder, backups: ProfileArchives())
        let libraries = DiskLibraries(folder: folder, writer: writer, settings: settings, changes: .default)
        let directory = ProfileDirectory(websites: WebsiteStores(data: WebKitData(settings: settings, proxy: proxy)),
                                         libraries: ProfileLibraries(files: libraries),
                                         storage: DiskProfiles(files: files, settings: settings),
                                         deletion: deletion)
        // Only the running application's sync adapters use process notifications.
        directory.changeForwarding = directory.changes.sink { spaces in
            NotificationCenter.default.post(name: Spaces.changed, object: spaces)
        }
        return directory
    }

    func dependencies(for space: UUID) -> ProfileDependencies {
        ProfileDependencies(id: profile(of: space), directory: self)
    }
}

extension Browser {
    var directory: ProfileDirectory { windows.directory }
}
