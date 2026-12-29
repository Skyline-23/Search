import Combine
import SwiftUI

/// The dot's menu: the spaces, then what can be done to the one on screen.
@MainActor
enum SpaceMenu {
    private enum Command: BrowserMenuCommand {
        case icon(UUID, String)
        case visit(UUID)
        case create
        case rename(UUID, name: String)
        case colour
        case signIns(UUID, shared: Bool)
        case move(UUID, to: Int)
        case moveProfile(by: Int)
        case fold(Bool)
        case useDefaultFolder(UUID)
        case currentFolder
        case chooseFolder(UUID)
        case convert(UUID)
        case delete(UUID, name: String, own: Bool)
        case deleteProfile(UUID, profile: String, lastSpace: String)

        func perform(in browser: Browser) {
            switch self {
            case .icon(let id, let symbol):
                browser.setSpaceIcon(id, to: symbol)
            case .visit(let id):
                browser.goToSpace(id)
            case .create:
                browser.askForSpace()
            case .rename(let id, let name):
                let questions = browser.windows.questions
                let choice = questions.name("Rename Space", placeholder: name, initial: name, confirm: "Rename")
                questions.replies.observe(choice) { answer in
                    answer.sink { browser.renameSpace(id, to: $0) }
                }
            case .colour:
                // While the menu is tracking, a popover would close with it.
                DispatchQueue.main.async { [weak browser] in
                    if let browser { SpaceLookPopover.show(for: browser) }
                }
            case .signIns(let id, let shared):
                browser.askSpaceSignIns(id, to: shared)
            case .move(let id, let index):
                browser.moveSpace(id, to: index)
            case .moveProfile(let step):
                browser.profileStores.profiles.move(browser.profileID, by: step)
            case .fold(let fold):
                browser.foldAllGroups(fold)
            case .useDefaultFolder(let id):
                browser.setSpaceDownloads(id, to: nil)
            case .currentFolder:
                break
            case .chooseFolder(let id):
                let questions = browser.windows.questions
                questions.replies.observe(questions.folder()) { folder in
                    folder.sink { browser.setSpaceDownloads(id, to: $0) }
                }
            case .convert(let id):
                browser.askFolderFromSpace(id)
            case .delete(let id, let name, let own):
                let questions = browser.windows.questions
                let choice = questions.sure("Delete “\(name)”?",
                                            detail: own ? "Its tabs close, and its cookies and sign-ins are erased from this Mac. History and bookmarks stay."
                                                        : "Its tabs and pins close. Your sign-ins, history and bookmarks stay.",
                                            confirm: "Delete")
                questions.replies.observe(choice) { answer in
                    answer.sink {
                        browser.deleteSpace(id)
                    }
                }
            case .deleteProfile(let id, let profile, let name):
                let questions = browser.windows.questions
                let choice = questions.sure("Delete “\(profile)”?",
                                            detail: "“\(name)” is its last space. The profile's windows close, its spaces go with their tabs and pins, and its cookies, sign-ins, history and bookmarks are erased from this Mac.",
                                            confirm: "Delete", returnCancels: true)
                questions.replies.observe(choice) { answer in
                    answer.sink {
                        browser.profileStores.profiles.delete(id)
                    }
                }
            }
        }
    }

    /// The icons a space can wear, its own ticked: the menu's Icon, and a
    /// space's panel's icon double-clicked (SpacesSpread.swift).
    static func icons(for space: Space, in browser: Browser) -> NSMenu {
        let icons = NSMenu()
        for (symbol, name) in zip(Spaces.icons, Spaces.iconNames) {
            let choice = Command.icon(space.id, symbol).item(name, in: browser, checked: space.symbol == symbol)
            // A size up from the menu's own, to tell the symbols apart
            // before picking one (#1849).
            choice.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
                .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
            // The symbol is the choice.
            choice.showImageAlways()
            icons.addItem(choice)
        }
        return icons
    }

    /// Those icons on their own, under the pointer, for space `space`.
    static func showIcons(for space: Space, in browser: Browser) {
        icons(for: space, in: browser).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// The icons' menu for space `space`, its item `name` picked as a click
    /// would pick it: for the bench, which shows no menu.
    static func pickIcon(_ name: String, for space: Space, in browser: Browser) {
        let menu = icons(for: space, in: browser)
        guard let at = menu.items.firstIndex(where: { $0.title == name }) else { return }
        menu.performActionForItem(at: at)
    }

    /// A space's icon for the menu, in its colour if it has one.
    private static func image(_ symbol: String, tint: Color?) -> NSImage? {
        let plain = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        guard let tint else { return plain }
        return plain?.withSymbolConfiguration(.init(paletteColors: [NSColor(tint)]))
    }

    static func show(for browser: Browser) {
        SpaceLookPopover.anchor = NSEvent.mouseLocation
        menu(for: browser).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// The menu itself, for show() to pop up, and for the bench to read.
    static func menu(for browser: Browser) -> NSMenu {
        let menu = NSMenu()
        // With profiles in one window, every profile's spaces under its name,
        // ⌃1–⌃9 counting through them all (see OneWindow.swift).
        let lists: [(name: String?, spaces: [Space])] = browser.merges
            ? browser.profileStores.profiles.list.map { profile in
                (profile.name, profile.id == browser.profileID ? browser.spaces : browser.directory.rows.spaces(for: profile.id))
            }
            : [(nil, browser.spaces)]
        var index = 0
        for list in lists where !list.spaces.isEmpty {
            if let name = list.name { menu.addItem(.sectionHeader(title: name)) }
            for space in list.spaces {
                let key = index < 9 ? "\(index + 1)" : ""
                let entry = Command.visit(space.id).item(space.name, in: browser, key: key, checked: space.id == browser.spaceID)
                entry.image = image(space.symbol, tint: space.tint)
                entry.showImageAlways()
                menu.addItem(entry)
                index += 1
            }
        }
        menu.addItem(.separator())
        menu.addItem(Command.create.item("New Space…", in: browser))
        // The profiles, once there is more than one (see Profiles.swift).
        // It switches the window's profile, the one ticked; it doesn't move
        // the space, so it isn't named like one of the space's own settings.
        if browser.profileStores.profiles.several {
            menu.addItem(.separator())
            let profiles = NSMenu()
            for entry in ProfileMenu.items(for: browser) { profiles.addItem(entry) }
            let holder = NSMenuItem(title: "Switch to Profile", action: nil, keyEquivalent: "")
            holder.submenu = profiles
            menu.addItem(holder)
        }
        menu.addItem(.separator())
        let here = browser.space
        let rename = Command.rename(here.id, name: here.name)
        menu.addItem(rename.item("Rename “\(here.name)”…", in: browser))
        let icon = NSMenuItem(title: "Icon", action: nil, keyEquivalent: "")
        icon.submenu = icons(for: here, in: browser)
        menu.addItem(icon)
        // Everything the space can wear, in one popover (see SpaceLookPicker).
        menu.addItem(Command.colour.item("Colour…", in: browser))
        // Whether its tabs share the other spaces' cookies or keep their
        // own. Chosen when it is made; changed here, with the tabs reopened
        // in the other store (see Browser.setSpaceSignIns).
        let signIns = NSMenuItem(title: "Sign-ins", action: nil, keyEquivalent: "")
        signIns.submenu = NSMenu()
        let own = browser.directory.ownsStore(here.id)
        signIns.submenu?.addItem(Command.signIns(here.id, shared: true)
            .item("Signed In with Your Other Spaces", in: browser, checked: !own))
        signIns.submenu?.addItem(Command.signIns(here.id, shared: false)
            .item("Signed Out, with Its Own Cookies", in: browser, checked: own))
        menu.addItem(signIns)
        // The order is the swipe's, and ⌃1–⌃9's. With profiles in one
        // window, past its profile's first or last space the move takes the
        // whole profile past the one beside it, so any profile can come first.
        if let at = browser.spaces.firstIndex(where: { $0.id == here.id }) {
            if at > 0 {
                menu.addItem(Command.move(here.id, to: at - 1).item("Move Left", in: browser))
            } else if browser.profileBeyond(-1) != nil {
                menu.addItem(Command.moveProfile(by: -1).item("Move Left", in: browser))
            }
            if at < browser.spaces.count - 1 {
                menu.addItem(Command.move(here.id, to: at + 1).item("Move Right", in: browser))
            } else if browser.profileBeyond(1) != nil {
                menu.addItem(Command.moveProfile(by: 1).item("Move Right", in: browser))
            }
        }
        // Every group of this space, folded or opened at once, as in Arc.
        if browser.prefs.usesTabGroups, !browser.tabGroups.isEmpty {
            menu.addItem(.separator())
            let fold = Command.fold(true).item("Fold All Groups", in: browser)
            fold.isEnabled = browser.canFoldAllGroups
            let unfold = Command.fold(false).item("Unfold All Groups", in: browser)
            unfold.isEnabled = browser.canUnfoldAllGroups
            menu.autoenablesItems = false
            menu.addItem(fold)
            menu.addItem(unfold)
            menu.addItem(.separator())
        }
        // Where this space's downloads go, in one place: the folder in
        // Settings, or one of its own.
        let folder = here.downloads.map { URL(fileURLWithPath: $0).lastPathComponent }
        let places = NSMenu()
        places.addItem(Command.useDefaultFolder(here.id).item("Same as Settings", in: browser, checked: folder == nil))
        if let folder {
            places.addItem(Command.currentFolder.item("“\(folder)”", in: browser, checked: true))
        }
        places.addItem(.separator())
        places.addItem(Command.chooseFolder(here.id).item("Choose Folder…", in: browser))
        let downloads = NSMenuItem(title: "Downloads", action: nil, keyEquivalent: "")
        downloads.submenu = places
        menu.addItem(downloads)
        // Its pins and tabs into a bookmarks folder of its name (SpaceFolders.swift).
        menu.addItem(.separator())
        menu.addItem(Command.convert(here.id).item("Convert “\(here.name)” to Folder…", in: browser))
        if browser.canDeleteSpace(here.id) {
            menu.addItem(.separator())
            // Signed in with the others, it has no cookies of its own to erase.
            let delete = Command.delete(here.id, name: here.name, own: own)
            menu.addItem(delete.item("Delete “\(here.name)”…", in: browser))
        } else if browser.spaces.count == 1, browser.profileID != Profile.personalID {
            // A profile's last space goes with the profile.
            let profile = browser.profileStores.profiles.profile(browser.profileID)
            menu.addItem(.separator())
            let delete = Command.deleteProfile(profile.id, profile: profile.name, lastSpace: here.name)
            menu.addItem(delete.item("Delete Profile “\(profile.name)”…", in: browser))
        }
        return menu
    }
}
