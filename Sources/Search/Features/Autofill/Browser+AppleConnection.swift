import AppKit
import Combine

extension Browser {
    /// The row that connects Apple Passwords: the pairing starts, and the
    /// code is typed into a small card of Search's own where the list was,
    /// not in Settings. Once paired, the caret goes back to the box and the
    /// accounts come up under it.
    func connectApplePasswords() {
        credentials.lowering?.cancel()
        // The same half second as any row: a click already on its way when
        // a page put the caret in a box isn't a choice.
        guard let list = suggesting, Date().timeIntervalSince(list.shown) > 0.5 else { return }
        suggesting = nil
        beginApplePairing(on: list.tab, at: list.spot)
    }

    /// "Open Passwords App": the app comes up looking for the page's host,
    /// brought up by Apple's helper, or by Search itself if the helper
    /// couldn't be told. The box is looked at afresh next time the caret
    /// is in it, so an account given this site in the app meanwhile comes
    /// up under it.
    func openApplePasswordsApp() {
        credentials.lowering?.cancel()
        guard let list = suggesting, list.appleOpen, let host = list.appleHost,
              Date().timeIntervalSince(list.shown) > 0.5
        else { return }
        suggesting = nil
        credentials.looked = nil
        guard !applePasswords.openApp(searching: host), !Store.testing,
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords")
        else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// "Use your Apple passwords?" clicked: the switch turned on, as in
    /// Settings › Passwords, and the pairing card where the list was. Once
    /// paired, the caret goes back to the box and the accounts come up.
    func useApplePasswords() {
        credentials.lowering?.cancel()
        guard let list = suggesting, list.appleOffer != nil, Date().timeIntervalSince(list.shown) > 0.5 else { return }
        credentials.offerAnswered = true
        suggesting = nil
        prefs.applePasswords = true
        beginApplePairing(on: list.tab, at: list.spot)
    }

    /// The offer's ✕: "don't offer again", anywhere. The rest of the list
    /// stays.
    func neverOfferApplePasswords() {
        credentials.lowering?.cancel()
        guard var list = suggesting, list.appleOffer != nil, Date().timeIntervalSince(list.shown) > 0.5 else { return }
        credentials.appleOffer.dismissed()
        credentials.offerAnswered = true
        list.appleOffer = nil
        let empty = list.logins.isEmpty && list.passkeys.isEmpty && list.apple.isEmpty && !list.appleConnect
            && !list.appleOpen && list.contacts.isEmpty && list.cards.isEmpty
        suggesting = empty ? nil : list
    }

    /// For a test run only: the offer under a box of `tab`, as `hang` puts
    /// it up, `age` seconds ago; or (nil) the list taken down as the caret
    /// leaving takes it.
    func testOffer(on tab: Tab.ID?, site: String = "example.com", age: TimeInterval = 1) {
        guard Store.testing else { return }
        guard let tab else { suggesting = nil; return }
        var list = Suggesting(tab: tab, spot: CGRect(x: 40, y: 120, width: 280, height: 30), logins: [], host: site,
                              clear: false, appleOffer: site)
        list.shown = Date().addingTimeInterval(-age)
        suggesting = list
        credentials.appleOffer.shown(on: site)
    }

    /// For a test run only: `list` hung up as `hang` puts one up.
    func testSuggest(_ list: Suggesting) {
        guard Store.testing else { return }
        suggesting = list
    }

    struct ApplePairing: Equatable {
        let tab: Tab.ID
        let spot: CGRect
    }

    var applePasswords: ApplePasswords { signIn.apple }

    func beginApplePairing(on tab: Tab.ID, at spot: CGRect) {
        let apple = applePasswords
        applePairing = ApplePairing(tab: tab, spot: spot)
        credentials.pairingWatch = apple.$state
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                MainActor.assumeIsolated {
                    if state == .paired { self?.endApplePairing(paired: true) }
                }
            }
        if apple.state == .idle { Task { await apple.connect() } }
    }

    /// The card goes. Paired: the caret back in the page's box, which says
    /// so again (focusin), and its accounts are asked for. Cancelled: the
    /// helper is stopped and its window with it.
    func endApplePairing(paired: Bool) {
        guard let pairing = applePairing else { return }
        applePairing = nil
        credentials.pairingWatch = nil
        if !paired, applePasswords.state != .paired { applePasswords.disconnect() }
        // Only the page it was asked from, still in front: never another.
        guard pairing.tab == activeID, let tab = tabs.first(where: { $0.id == pairing.tab }),
              let web = tab.built, let window = web.window
        else { return }
        credentials.looked = nil
        credentials.pickedInto = nil
        window.makeFirstResponder(web)
    }
}
