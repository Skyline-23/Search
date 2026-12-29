import WebKit

extension ProfileDirectory {
    static func production(windows: @escaping () -> Browsers) -> ProfileDirectory {
        let websites = WebsiteStores(
            personal: { Store.websites },
            create: { id in
                let store = WKWebsiteDataStore(forIdentifier: id)
                if Store.keepsSignIns { Store.followSignIns(store) } else { Store.followCookies(store) }
                return store
            },
            attach: { BrowserProxy.shared.attach($0, profile: $1) },
            isPersonal: { Store.testing && !Store.ownContainer && $0 == Store.probeStore(1) },
            wipe: Spaces.wipe, erase: Spaces.eraseStore
        )
        let libraries = ProfileLibraries(
            history: { History(file: $0) },
            bookmarks: { Bookmarks(file: $0) },
            remove: { Disk.remove(Store.file($0)) }
        )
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
