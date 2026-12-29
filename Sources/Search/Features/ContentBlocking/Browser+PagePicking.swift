import Foundation

extension Browser {
    func hidePicked(_ veil: Veil, in tab: Tab) {
        guard let host = curtain.host(of: tab.address) else { return }
        let selector = veil.selector
        // A private tab writes nothing down, hidden.json included: taken
        // off this page only.
        if tab.shy {
            tab.passingVeils.append(veil)
            tab.applyVeils(curtain.css(on: host) + tab.passingCSS)
            tab.stillShows(veil.target) { [weak self, weak tab] shows in
                guard let self, let tab, tab.passingVeils.contains(veil) else { return }
                guard shows else { return announce("Hidden on this page — ⌘Z puts it back") }
                tab.passingVeils.removeAll { $0 == veil }
                tab.applyVeils(curtain.css(on: host) + tab.passingCSS)
                announce(Self.keptOnScreen)
            }
            return
        }
        curtain.hide(veil, on: host)
        reveil(host)
        // Said once the page shows it gone, not before: a rule the page
        // outranks was announced as hidden, and listed, while the thing
        // stayed in front of you (#1270). One that didn't take is
        // neither kept nor listed.
        tab.stillShows(veil.target) { [weak self, weak tab] shows in
            guard let self, tab != nil else { return }
            guard shows else { return announce("Hidden — ⌘Z puts it back") }
            if let veil = curtain.veils(on: host).first(where: { $0.selector == selector }) {
                curtain.restore(veil, on: host)
            }
            reveil(host)
            announce(Self.keptOnScreen)
        }
    }

    func reshapePicked(_ veil: Veil, in tab: Tab) {
        guard let host = curtain.host(of: tab.address) else { return }
        let done = veil.shape?.resized == true ? "Resized" : "Moved"
        // A private tab writes nothing down: changed on this page only.
        if tab.shy {
            guard let list = Curtain.reshaped(veil, in: tab.passingVeils) else { return }
            tab.passingVeils = list
            tab.applyVeils(curtain.css(on: host) + tab.passingCSS)
            return announce(done + " on this page only. ⌘Z puts it back")
        }
        curtain.shape(veil, on: host)
        reveil(host)
        announce(done + ", kept for this site. ⌘Z puts it back")
    }
}
