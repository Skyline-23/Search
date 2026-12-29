import WebKit

extension Profiles {
    static var shared: Profiles { Shared.directory.profiles }

    /// Resolve the window registry only when closing a profile. Merely
    /// reading the catalogue cannot start the first browser or its services.
    static func production(in directory: ProfileDirectory, windows: @escaping () -> Browsers) -> Profiles {
        Profiles(initial: read(), persist: { [weak directory] list in
            directory?.rows.invalidate()
            persist(list)
        }, insertHome: { [weak directory] home in
            guard let directory else { return }
            directory.replace(directory.allSpaces() + [home])
        }, erase: { id in
            ProfileRemoval(windows: windows(), cleanup: .production).remove(id)
        })
    }

    // Process entry points used by app commands, sync and WebKit.
    // Windows and tabs receive their directory when they are made.
    static func store(_ id: UUID) -> WKWebsiteDataStore { Shared.directory.websites.profile(id) }
    static func profile(of store: WKWebsiteDataStore) -> UUID? { Shared.directory.profile(of: store) }
    static func history(_ id: UUID) -> History { Shared.directory.libraries.history(.profile(id)) }
    static func bookmarks(_ id: UUID) -> Bookmarks { Shared.directory.libraries.bookmarks(id) }
}

extension ProfileRemoval.Cleanup {
    static let production = Self(
        discardPanels: { SidePanelPages.shared.forgetKept() },
        eraseSpace: { id in
            Session.erase(space: id, .forGood)
            Twins.forget(id)
        },
        eraseBackups: { Backups.forget(spaces: $0) },
        eraseExtensions: { id in
            if #available(macOS 15.4, *) { Extensions.forgetProfile(id) }
        },
        forgetSignIns: { SharedSignIns.forget(profile: $0) },
        eraseClosedTabs: { id in
            Archive.forget(profile: id)
            ClosedWindows.forget(profileID: id)
        }
    )
}
