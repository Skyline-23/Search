import Foundation

extension Browser {
    /// Arc's sidebar brought over (see ImportArc.swift), or Zen's spaces read
    /// into its shape (see ImportZen.swift). Each of its spaces
    /// becomes a space here — the one of the same name if there is one,
    /// signed in with the others when Arc's used its first profile — its
    /// pinned list the space's tabs, asleep until gone to, folders opened
    /// out in their order; the favourites, the icons above every space of
    /// a profile in Arc, become the pins of that profile's spaces. A lone space, with spaces off, comes
    /// into the one there is; more than one turns spaces on. Nothing twice:
    /// a page already in the row, or a pin already there, isn't added again.
    @discardableResult
    func takeArc(_ sidebar: ArcSidebar, from source: ImportSource? = nil, profile: String? = nil)
        -> (spaces: Int, pins: Int, tabs: Int) {
        if privateWindow {
            return windows.regularWindow(profile: profileID, foreground: true).takeArc(sidebar, from: source, profile: profile)
        }
        var made = 0, pins = 0, added = 0
        // This profile's home as it was before: replaced by the spaces that
        // come in, below, if nothing was ever put in it.
        let home = homeSpaceID
        // Every address this brings in, for its icon below.
        var brought: [URL] = []
        var targets: [(id: UUID, space: ArcSidebar.Space?, profile: UUID)] = []
        // Arc's profiles become Search's (see Profiles.swift): its first,
        // "Default", is this window's; each other one a profile of the same
        // name, made if there is none, with its spaces in it, signed in
        // with that profile's own cookies.
        let others = Set(sidebar.spaces.map(\.profile)).subtracting(["Default"])
        let named = others.isEmpty ? [:] : (sidebar.profileNames ?? Arc.profileNames())
        var profileFor: [String: UUID] = ["Default": profileID]
        for folder in others.sorted() {
            let name = named[folder] ?? folder
            if let same = profileStores.profiles.list.first(where: { $0.id != profileID && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                profileFor[folder] = same.id
            } else {
                let home = sidebar.spaces.first { $0.profile == folder }
                    .map { Space(id: UUID(), name: $0.name, colour: 0, icon: $0.symbol, sharesSignIns: true) }
                profileFor[folder] = profileStores.profiles.add(named: name, home: home).id
                // Its first space, made with it, is a space this brought in.
                if home != nil { made += 1 }
            }
        }
        if sidebar.spaces.count > 1 || (prefs.usesSpaces && !sidebar.spaces.isEmpty) {
            if !prefs.usesSpaces { prefs.usesSpaces = true }
            var all = directory.allSpaces()
            let initialCount = all.count
            for arc in sidebar.spaces {
                let profile = profileFor[arc.profile] ?? profileID
                let mine = all.filter { $0.profileID == profile }
                if let same = mine.first(where: { $0.name.localizedCaseInsensitiveCompare(arc.name) == .orderedSame }) {
                    targets.append((same.id, arc, profile))
                } else {
                    let space = Space(id: UUID(), name: arc.name, colour: arc.colour, icon: arc.symbol, sharesSignIns: true,
                                      profile: profile == Profile.personalID ? nil : profile, gradient: arc.gradient)
                    all.append(space)
                    targets.append((space.id, arc, profile))
                    made += 1
                }
            }
            if all.count != initialCount {
                directory.replace(all)
                spaces = profileStores.spaces()
            }
        } else if let arc = sidebar.spaces.first, let profile = profileFor[arc.profile], profile != profileID {
            // A lone space of another Arc profile: that profile's first space.
            targets = [(profileStores.profiles.profile(profile).home, arc, profile)]
        } else {
            targets = [(spaceID, sidebar.spaces.first, profileID)]
            // The one space there is takes the Arc space's name and look,
            // while it still has the ones it started with: turned on later,
            // Spaces shows the space you brought, not a "Personal" beside it.
            if let arc = sidebar.spaces.first, let at = spaces.firstIndex(where: { $0.id == spaceID }),
               spaces[at].isFirst, spaces[at].name == Space.first().name, spaces[at].icon == nil, spaces[at].colour == 0 {
                spaces[at].name = arc.name
                spaces[at].icon = arc.symbol
                spaces[at].colour = arc.colour
                spaces[at].gradient = arc.gradient
                directory.save(spaces, profile: profileID)
            }
        }
        // The pins every space showed, from a Search spaces file: shared
        // again where shared pins show (below, once the home is settled),
        // else each space's own.
        let sharesEverySpace = !sidebar.everySpace.isEmpty && prefs.showsSharedPins
        let everySpace = sharesEverySpace ? [] : sidebar.everySpace
        for target in targets {
            var defs = windows.pins.defs(target.id)
            // The pins this space had before any of this, for telling a
            // favourite that is already here from one this import is adding.
            let had = defs
            // The space's own pins, for a browser that keeps them by space;
            // else its profile's favourites, as Arc shows them above it.
            let favourites = (target.profile == profileID ? everySpace : [])
                + (target.space?.favorites ?? target.space.flatMap { sidebar.favoritesByProfile[$0.profile] } ?? sidebar.favorites)
            // A favourite whose site is already pinned is the pin you have,
            // however far it has gone from the address it was pinned at: Gmail
            // pinned at mail.google.com answers at mail.google.com/mail/u/0/,
            // and comparing the two as strings brought it in a second time.
            // Only against the pins that were already here: two favourites of
            // Arc's own on one site are two favourites, and stay two.
            for favourite in favourites where !had.contains(where: { Browser.samePin($0, favourite.url) })
                && !defs.contains(where: { $0.home == favourite.url.absoluteString }) {
                let host = favourite.url.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
                defs.append(PinDef(id: UUID(), letter: host.first.map { String($0).uppercased() } ?? "•",
                                   home: favourite.url.absoluteString, title: favourite.title, name: favourite.name, titled: true))
                pins += 1
                brought.append(favourite.url)
            }
            let pinned = Browser.opened(target.space?.pinned ?? [])
            brought += pinned.map(\.item.url)
            // Arc's pinned list, split the way Arc itself holds it. A page it
            // keeps loose is a page you keep, which is what a row is for, so
            // it comes in as one. A page it filed in a folder stays a tab in a
            // group of that name, because a pin is never in a group and the
            // folder is the thing that would be lost (see #478). With rows off
            // nothing is split: the whole list comes in as tabs, as before.
            // With Pin folders on as well, the folders come too, nested as
            // Arc nests them (see PinTree.fromArc), and every page is a row:
            // nothing is left over for a tab group.
            let folded = prefs.listsPins && prefs.pinFolders
            let filed = folded ? PinTree.fromArc(target.space?.pinned ?? [], into: windows.pins.folders(target.id)) : nil
            let rows: [(item: ArcSidebar.Item, folder: UUID?)] = filed?.pages
                ?? (prefs.listsPins ? pinned.filter { $0.folder == nil }.map { ($0.item, nil) } : [])
            for page in rows where !had.contains(where: { Browser.samePin($0, page.item.url) })
                && !defs.contains(where: { $0.home == page.item.url.absoluteString }) {
                let host = page.item.url.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
                defs.append(PinDef(id: UUID(), letter: host.first.map { String($0).uppercased() } ?? "•",
                                   home: page.item.url.absoluteString, title: page.item.title,
                                   name: page.item.name, listed: true, folder: page.folder, titled: true))
                pins += 1
            }
            if let filed {
                // Before the pins, so the row rebuilt for them finds their folders.
                let before = Set(windows.pins.folders(target.id).map(\.id))
                windows.pins.setFolders(target.id, PinTree.withoutEmpty(filed.folders, keeping: before, pins: defs), from: self)
            }
            windows.pins.set(target.id, defs, from: self)
            let pages = (folded ? [] : rows.isEmpty ? pinned : pinned.filter { $0.folder != nil })
                + (target.space?.open ?? []).map { ($0.item, $0.group) }
            brought += (target.space?.open ?? []).map(\.item.url)
            if target.profile == profileID {
                pinsChanged(in: target.id)
                added += takeAsleep(pages, into: target.id)
            } else if let owner = windows.all.first(where: { $0.profileID == target.profile && $0.usesFiles }) {
                // Another profile's window holds that space's row.
                owner.pinsChanged(in: target.id)
                added += owner.takeAsleep(pages, into: target.id)
            } else {
                added += takeAsleep(pages, into: target.id, files: true)
            }
        }
        // The home there was before, untouched — no pins and no tab but an
        // empty one — is replaced by the spaces that came, as in Arc, rather
        // than left beside them as a "Personal" nobody uses.
        if targets.contains(where: { $0.profile == profileID && $0.id != home }), !targets.contains(where: { $0.id == home }),
           isUntouched(home) {
            deleteSpace(home)
        }
        // The spaces that came, made ahead of time as at launch, so a swipe
        // or the map shows their rows at once (idea 1109). Spaces turned on
        // above told the window while the list was still the old one, and
        // with Spaces already on (Set Up Like Arc first) nothing told it at
        // all: they stood empty beside this one until Spaces went off and on.
        if sharesEverySpace {
            var shared = windows.pins.shared(profileID)
            let had = shared
            for item in sidebar.everySpace where !had.contains(where: { Browser.samePin($0, item.url) })
                && !shared.contains(where: { $0.home == item.url.absoluteString }) {
                let host = item.url.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
                shared.append(PinDef(id: UUID(), letter: host.first.map { String($0).uppercased() } ?? "•",
                                     home: item.url.absoluteString, title: item.title, name: item.name, titled: true))
                pins += 1
                brought.append(item.url)
            }
            if windows.pins.setShared(shared, from: self) { sharedPinsChanged() }
        }
        if prefs.usesSpaces { preloadSpaces() }
        adoptIcons(for: brought, from: source, profile: profile)
        return (made, pins, added)
    }

    /// A space nothing was put in: no pins, and no tab but an empty one.
    func isUntouched(_ id: UUID) -> Bool {
        guard windows.pins.defs(id).isEmpty, windows.pins.folders(id).isEmpty else { return false }
        if let row = id == spaceID ? tabs : parked[id]?.tabs {
            return row.allSatisfy { $0.pin == nil && $0.isBlank && $0.pending == nil }
        }
        return windows.sessions.read(id).tabs.allSatisfy { $0.pin == nil && ($0.url.isEmpty || $0.url == "about:blank") }
    }

    /// Another browser's open tabs (see ImportSession.swift, and
    /// MozillaSession for Firefox and Zen), from
    /// the snapshot read when the sheet counted them, into this space (a
    /// Zen tab into the space of its space's name, when there is one): its
    /// pinned tabs as pins, the rest asleep at the end of the row, a grouped
    /// tab in the group of that name, made if missing and folded as it was.
    /// Kept whether or not tab groups are turned on, as takeAsleep keeps
    /// Arc's folders. Nothing twice: a page already in the row, or a pin
    /// already there, isn't added again.
    @discardableResult
    func takeSession(_ snapshot: SessionImport.Snapshot, from source: ImportSource? = nil, profile: String? = nil)
        -> (pins: Int, tabs: Int, groups: Int) {
        if privateWindow {
            return windows.regularWindow(profile: profileID, foreground: true).takeSession(snapshot, from: source, profile: profile)
        }
        let all = snapshot.capped().windows.joined()
        var brought: [URL] = []
        var defs = windows.pins.defs(spaceID)
        let had = defs
        for page in all where page.pinned && !had.contains(where: { Browser.samePin($0, page.url) })
            && !defs.contains(where: { $0.home == page.url.absoluteString }) {
            let host = page.url.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
            defs.append(PinDef(id: UUID(), letter: host.first.map { String($0).uppercased() } ?? "•",
                               home: page.url.absoluteString, title: page.title, name: nil, titled: true))
            brought.append(page.url)
        }
        let pins = defs.count - had.count
        if pins > 0 {
            windows.pins.set(spaceID, defs, from: self)
            pinsChanged(in: spaceID)
        }
        // A tab open in one of Zen's spaces goes to the space here of that
        // name — the one its spaces import made, or one you already had —
        // asleep at the end of its row; the rest come into this one
        // (idea 1116).
        var elsewhere: [UUID: [SessionImport.Tab]] = [:]
        var order: [UUID] = []
        var here: [SessionImport.Tab] = []
        for page in all where !page.pinned {
            let name = page.space.flatMap { snapshot.spaceNames[$0] }
            let target = name.flatMap { name in spaces.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }?.id }
            if let target, target != spaceID {
                if elsewhere[target] == nil { order.append(target) }
                elsewhere[target, default: []].append(page)
            } else {
                here.append(page)
            }
        }
        var placed = 0
        for target in order {
            let pages = elsewhere[target] ?? []
            placed += takeAsleep(pages.map { page in
                (ArcSidebar.Item(title: page.title, url: page.url), page.group.flatMap { snapshot.groups[$0]?.title })
            }, into: target)
            brought += pages.map(\.url)
        }
        var seen = Set(tabs.compactMap { ($0.pending ?? $0.address)?.absoluteString })
        let new = here.filter { seen.insert($0.url.absoluteString).inserted }
        var groups = tabGroups
        var made: [SessionImport.Token: UUID] = [:]
        func group(_ token: SessionImport.Token?) -> UUID? {
            guard let token, let found = snapshot.groups[token] else { return nil }
            if let id = made[token] { return id }
            let id = groups.first(where: { $0.name == found.title })?.id ?? {
                let fresh = TabGroup(id: UUID(), name: found.title, collapsed: found.collapsed)
                groups.append(fresh)
                return fresh.id
            }()
            made[token] = id
            return id
        }
        tabs += new.map { page in
            let tab = Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))
            prepare(tab)
            tab.restore(url: page.url, title: page.title)
            tab.groupID = group(page.group)
            return tab
        }
        let newGroups = groups.count - tabGroups.count
        if groups != tabGroups {
            tabGroups = groups
            arrangeGroupedTabs()
        }
        if !new.isEmpty || pins > 0 {
            writeRow(spaceID, session(tabs, active: activeID, groups: tabGroups, splits: splits), now: true)
        }
        brought += new.map(\.url)
        adoptIcons(for: brought, from: source, profile: profile)
        return (pins, new.count + placed, newGroups)
    }

    /// The icons for what Arc's side of the import brought in, from Arc's own
    /// cache, as the bookmarks take theirs (see takeBookmarks). A pin and a
    /// tab read the icon cache as they are made, and these were made a moment
    /// ago, when nothing had been put there for them yet: without this every
    /// one of them wears a letter until its page is opened, which is the only
    /// other way an icon arrives (see Favicons.fetch).
    private func adoptIcons(for urls: [URL], from source: ImportSource?, profile: String?) {
        guard let source, !urls.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            let icons = source.icons(profile: profile, for: urls)
            guard !icons.isEmpty else { return }
            Task { @MainActor in
                for (host, data) in icons { await self.pageServices.display.icons.adopt(data, for: host) }
                // The ones made before the icons arrived, now that they are here.
                for tab in self.tabs + self.parkedTabs where tab.icon == nil { tab.adoptIcon() }
                self.objectWillChange.send()
            }
        }
    }

    /// Whether a pin is the one a favourite would make: the same site, and
    /// one address inside the other (mail.google.com and
    /// mail.google.com/mail/u/0/), or failing a site to compare (a file, an
    /// about: page), the same address. github.com/me and github.com/work are
    /// two pins, and stay two. A site is its host without the www. that is
    /// not part of who it is, as a pin's letter already reads it, and its
    /// port: localhost:3000 and localhost:5173 are two sites.
    static func samePin(_ pin: PinDef, _ url: URL) -> Bool {
        guard let home = URL(string: pin.home), let mine = site(of: url), let theirs = site(of: home) else {
            return pin.home == url.absoluteString
        }
        guard mine == theirs else { return false }
        let a = folder(of: url), b = folder(of: home)
        return a.hasPrefix(b) || b.hasPrefix(a)
    }

    private static func site(of url: URL) -> String? {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        let name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return url.port.map { "\(name):\($0)" } ?? name
    }

    /// The path, ending in a slash, so that /me is never taken for the start of /media.
    private static func folder(of url: URL) -> String {
        let path = url.path().lowercased()
        return path.hasSuffix("/") ? path : path + "/"
    }

    /// Arc's pinned list, folders opened out in their order, each page with
    /// the top folder it came from: a tab group's name, when groups are on.
    private static func opened(_ nodes: [ArcSidebar.Node], in folder: String? = nil) -> [(item: ArcSidebar.Item, folder: String?)] {
        nodes.flatMap { node -> [(item: ArcSidebar.Item, folder: String?)] in
            switch node {
            case .item(let item): [(item, folder)]
            case .folder(let inner): opened(inner.items, in: folder ?? inner.title)
            }
        }
    }

    /// Pages as tabs at the end of a space's row, asleep: the row on
    /// screen, a parked one, or the one saved for a space not brought up.
    /// With tab groups on, a page from one of Arc's folders goes into the
    /// group of that name in the space, made if there is none; with them
    /// off, the folders stay opened out. Groups are never turned on here.
    /// `files`: a space of another profile no window is in, its row written
    /// straight into the profile's session file.
    private func takeAsleep(_ items: [(item: ArcSidebar.Item, folder: String?)], into space: UUID, files: Bool = false) -> Int {
        func asleep(_ item: ArcSidebar.Item) -> Tab {
            let tab = Tab(services: pageServices, configuration: pageServices.configuration(space: space))
            prepare(tab)
            tab.restore(url: item.url, title: item.title, name: item.name)
            return tab
        }
        func fresh(_ have: [String]) -> [(item: ArcSidebar.Item, folder: String?)] {
            var seen = Set(have)
            return items.filter { seen.insert($0.item.url.absoluteString).inserted }
        }
        /// The group a folder's pages go into, by name, made if missing.
        /// Kept whether or not tab groups are turned on, as the session keeps
        /// them (see Session.Shape.groups): a folder Arc had is a name this
        /// import is the only chance to learn, and turning groups on later
        /// finds it waiting rather than gone.
        func group(_ folder: String?, in groups: inout [TabGroup]) -> UUID? {
            guard let folder else { return nil }
            if let same = groups.first(where: { $0.name == folder }) { return same.id }
            let made = TabGroup(id: UUID(), name: folder, collapsed: false)
            groups.append(made)
            return made.id
        }
        if files {
            var saved = windows.sessions.read(space)
            var groups = saved.groups ?? []
            let new = fresh(saved.tabs.map(\.url))
            saved.tabs += new.map { page in
                Session.Entry(url: page.item.url.absoluteString, title: page.item.title,
                              name: page.item.name, groupID: group(page.folder, in: &groups))
            }
            saved.groups = groups
            windows.sessions.write(space, saved, true)
            return new.count
        }
        if space == spaceID {
            let new = fresh(tabs.compactMap { ($0.pending ?? $0.address)?.absoluteString })
            var groups = tabGroups
            tabs += new.map { page in
                let tab = asleep(page.item)
                tab.groupID = group(page.folder, in: &groups)
                return tab
            }
            if groups != tabGroups {
                tabGroups = groups
                arrangeGroupedTabs()
            }
            writeRow(spaceID, session(tabs, active: activeID, groups: tabGroups, splits: splits), now: true)
            return new.count
        }
        // A parked row's groups are the ones saved for it (see allRows).
        var saved = readRow(space)
        var groups = parked[space]?.groups ?? saved.groups ?? []
        if var row = parked[space] {
            let new = fresh(row.tabs.compactMap { ($0.pending ?? $0.address)?.absoluteString })
            row.tabs += new.map { page in
                let tab = asleep(page.item)
                tab.groupID = group(page.folder, in: &groups)
                return tab
            }
            row.groups = groups
            parked[space] = row
            // The tabs with their groups, now: written with the groups
            // alone, the pages lived only in memory until the space was
            // gone to, and a quit before that lost them (idea 1633).
            writeSession(now: true, space: space, row: row)
            return new.count
        }
        let new = fresh(saved.tabs.map(\.url))
        saved.tabs += new.map { page in
            Session.Entry(url: page.item.url.absoluteString, title: page.item.title,
                          name: page.item.name, groupID: group(page.folder, in: &groups))
        }
        saved.groups = groups
        writeRow(space, saved, now: true)
        return new.count
    }
}
