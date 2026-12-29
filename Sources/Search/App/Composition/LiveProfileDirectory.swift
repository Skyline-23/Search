import Combine
import WebKit

@MainActor
private struct WebKitData: WebsiteDataAccess {
    var personal: WKWebsiteDataStore { Store.websites }

    func create(_ id: UUID) -> WKWebsiteDataStore {
        let store = WKWebsiteDataStore(forIdentifier: id)
        if Store.keepsSignIns { Store.followSignIns(store) } else { Store.followCookies(store) }
        return store
    }

    func attach(_ store: WKWebsiteDataStore, profile: UUID) { BrowserProxy.shared.attach(store, profile: profile) }
    func isPersonal(_ id: UUID) -> Bool { Store.testing && !Store.ownContainer && id == Store.probeStore(1) }
    func wipe(_ store: WKWebsiteDataStore, id: UUID) { Spaces.wipe(store, id: id) }
    func erase(_ store: WKWebsiteDataStore?, id: UUID) { Spaces.eraseStore(store, id: id) }
}

@MainActor
struct DiskLibraries: LibraryFiles {
    func openHistory(_ file: String) -> History { History(file: file) }
    func openBookmarks(_ file: String) -> Bookmarks { Bookmarks(file: file) }
    func remove(_ file: String) { Disk.remove(Store.file(file)) }
}

struct ProfileArchives: ProfileFileBackups {
    func restore(_ file: URL, reads: (Data) -> Bool) -> Data? { Store.recover(file, reads: reads) }
    func before(replacing file: URL, bytes: Int) { Backups.before(replacing: file, with: bytes) }
    func wrote(_ file: URL, _ data: Data) { Backups.wrote(file, data) }
}

extension ProfileFiles {
    static var application: Self { Self(folder: Store.folder, backups: ProfileArchives()) }
}

extension Profiles {
    nonisolated static func read() -> [Profile] { ProfileFiles.application.readProfiles() }
}

extension ProfileDirectory {
    static func production() -> ProfileDirectory {
        let directory = ProfileDirectory(websites: WebsiteStores(data: WebKitData()),
                                         libraries: ProfileLibraries(files: DiskLibraries()),
                                         storage: DiskProfiles(files: .application, settings: Store.settings),
                                         deletion: AppProfileDeletion())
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
