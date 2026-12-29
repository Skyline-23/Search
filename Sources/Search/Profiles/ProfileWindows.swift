import Foundation

extension Profiles {
    /// Profile 1–9 (Settings › Shortcuts): the Nth in the profiles' order,
    /// as File › Profile would bring it. Nothing past the last (#1437).
    static func go(index: Int, from browser: Browser) {
        let list = browser.profileStores.profiles.list
        guard list.count > 1, list.indices.contains(index), list[index].id != browser.profileID else { return }
        browser.windows.open(profile: list[index].id)
    }

    /// Next Profile and Previous Profile: the one after or before this
    /// window's, round from the last to the first (#1437).
    static func step(_ step: Int, from browser: Browser) {
        let list = browser.profileStores.profiles.list
        guard list.count > 1, let here = list.firstIndex(where: { $0.id == browser.profileID }) else { return }
        go(index: (here + step + list.count) % list.count, from: browser)
    }
}

extension Browsers {
    /// A window of this profile: the one already open in front, or a new
    /// one at the space it was last in, its tabs read back from the
    /// profile's own files when no window of it is open.
    /// With profiles in one window, the profile's window takes the place of
    /// the one in front instead (see OneWindow.swift).
    @discardableResult
    func open(profile id: UUID) -> Browser {
        if mergesProfiles, let here = front, here.isOpen, here.regularWindow, here.profileID != id {
            return join(profile: id, from: here)
        }
        if let open = all.last(where: { $0.profileID == id && ($0.isOpen || $0.tucked) && $0.regularWindow }) {
            show(open)
            return open
        }
        let browser = makeWindow(record: WindowRecord(space: lastSpace(profile: id)))
        open(browser, frame: nil)
        return browser
    }

    /// The space a profile's window was last in, or its home.
    func lastSpace(profile id: UUID) -> UUID {
        application.defaults.string(forKey: "space.current.\(id.uuidString)").flatMap(UUID.init)
            .flatMap { last in application.directory.spaces(of: id).first { $0.id == last }?.id }
            ?? application.directory.profiles.profile(id).home
    }
}
