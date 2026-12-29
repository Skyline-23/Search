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
private struct DiskLibraries: LibraryFiles {
    func openHistory(_ file: String) -> History { History(file: file) }
    func openBookmarks(_ file: String) -> Bookmarks { Bookmarks(file: file) }
    func remove(_ file: String) { Disk.remove(Store.file(file)) }
}

@MainActor
private struct DiskProfiles: ProfileStorage, SpaceStorage {
    func loadProfiles() -> [Profile] { Profiles.read() }
    func saveProfiles(_ profiles: [Profile]) { Profiles.persist(profiles) }
    func loadLayout() -> SpaceLayout { Spaces.layout() }
    func saveSpaces(_ spaces: [Space]) -> Bool { Spaces.persist(spaces) }
}

extension ProfileDirectory {
    static func production() -> ProfileDirectory {
        let directory = ProfileDirectory(websites: WebsiteStores(data: WebKitData()),
                                         libraries: ProfileLibraries(files: DiskLibraries()),
                                         storage: DiskProfiles(), deletion: AppProfileDeletion())
        // Only the running application's sync adapters use process notifications.
        directory.changeForwarding = directory.changes.sink { spaces in
            NotificationCenter.default.post(name: Spaces.changed, object: spaces)
        }
        return directory
    }

    func dependencies(for space: UUID) -> ProfileDependencies {
        let id = profile(of: space)
        return ProfileDependencies(
            id: id, profiles: profiles, bookmarks: libraries.bookmarks(id),
            spaces: { self.spaces(of: id) }, mainHistory: { [libraries] in libraries.history(.profile(id)) },
            histories: { self.histories(of: id) }, history: history(for:), owner: websites.owner(of:)
        )
    }
}

extension Browser {
    var directory: ProfileDirectory { windows.application.directory }
}
