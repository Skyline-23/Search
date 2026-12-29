import Foundation

extension Browser {
    func playersWillChange() {
        guard prefs.showsPlayer else { return }
        objectWillChange.send()
        // Tucked behind another profile's window, its rows are drawn
        // there too (idea 1511).
        if tucked, let head = OneWindow.head(of: self), head !== self { head.objectWillChange.send() }
    }

    func holdPlayers(for tab: Tab, otherwise: Tab?) -> [Tab.ID] {
        let ids = [tab.id, otherwise?.id].compactMap { $0 }
        for id in ids { playback.holds.begin(id) }
        return ids
    }

    func releasePlayers(_ ids: [Tab.ID]) {
        if ids.contains(where: sounding.contains) { playersWillChange() }
        for id in ids { playback.holds.end(id) }
    }

    /// ⌘⇧M. Whatever is making noise in this tab stops making noise.
    func pauseMedia() {
        if toLittle("tabs.mute") { return }
        guard let tab = active else { return }
        // An empty handler, not nil: see Tab.discard (#1031).
        tab.web.pauseAllMediaPlayback {}
        tab.services.connections.interacted(with: tab.web)
        announce("Paused")
    }
}
