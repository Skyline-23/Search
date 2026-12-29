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

extension ProfileDirectory {
    static func production(windows: @escaping () -> Browsers) -> ProfileDirectory {
        let websites = WebsiteStores(data: WebKitData())
        let libraries = ProfileLibraries(files: DiskLibraries())
        return ProfileDirectory(websites: websites, libraries: libraries,
                                profiles: { .production(in: $0, windows: windows) },
                                load: Spaces.layout, persist: Spaces.persist,
                                announce: { NotificationCenter.default.post(name: Spaces.changed, object: $0) })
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
