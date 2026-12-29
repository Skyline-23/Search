import Foundation
import Security

extension Browser {
    /// The caret in a sign-in box: the accounts kept for this site, and the
    /// Mac's passkeys for a page waiting for one, hang from the box, and go
    /// when the caret does. Nothing is filled on its own — the way Safari
    /// does it, and what a person expects.
    func hang(from tab: Tab, _ spot: CGRect?, passwords: Bool, name: Bool = false, wide: Bool = true, code: Bool = false,
                      fill: Tab.Fill? = nil) {
        guard let spot else {
            if credentials.field?.tab == tab.id { credentials.field = nil; credentials.appleAsk += 1 }
            if credentials.looked?.tab == tab.id { credentials.looked = nil }
            if credentials.pickedInto == tab.id { credentials.pickedInto = nil }
            if accountsAway?.tab == tab.id {
                // Out of sight already: gone now, not drawn for a last beat.
                if suggesting?.tab == tab.id { suggesting = nil }
                accountsAway = nil
            }
            guard suggesting?.tab == tab.id else { return }
            credentials.lowering?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, suggesting?.tab == tab.id else { return }
                suggesting = nil
            }
            credentials.lowering = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            return
        }
        credentials.lowering?.cancel()
        credentials.field = (tab.id, spot, passwords, name, code)
        // Escape was for the box the caret was in; this is another, or the
        // same one come back to. The half second starts again.
        if let away = accountsAway, away.tab == tab.id, away.visit != tab.fieldVisit {
            if suggesting?.tab == tab.id { suggesting?.shown = Date() }
            accountsAway = nil
        }
        // Picking the current password must not suppress a different
        // action when the caret moves to the new-password field.
        if case .generate = fill, credentials.pickedInto == tab.id { credentials.pickedInto = nil }
        guard tab.id == activeID, credentials.pickedInto != tab.id,
              let host = curtain.host(of: tab.pageAddress)
        else { return }
        // A page that came over plain http can have been written by
        // anyone on the way here — a café's network, a hotel's. It is
        // offered only what was kept from plain http too, never an
        // account kept from the https site of the same name.
        let inTheClear = tab.pageAddress?.scheme?.lowercased() == "http"
        // The same box, moved by a scroll: the list up follows it, keeping
        // its accounts and the moment it came up (a click is refused for
        // its first half second, which every frame used to start again);
        // a box with no accounts stays without, and the keychain isn't
        // asked again until the caret leaves.
        let frameKey = Self.gateFrame(tab.fieldFrame)?.origin ?? "page"
        if let looked = credentials.looked, looked.tab == tab.id, looked.host == host, looked.clear == inTheClear, looked.name == name,
           looked.wide == wide, looked.code == code, looked.fill == fill, credentials.lookedFrame == frameKey {
            // A keystroke in the box: the same accounts, narrowed.
            if var up = suggesting, up.tab == tab.id, up.spot != spot || up.typed != tab.fieldTyped {
                up.spot = spot
                up.typed = tab.fieldTyped
                suggesting = up
            }
            return
        }
        credentials.looked = (tab.id, host, inTheClear, name, wide, code, fill)
        credentials.lookedFrame = frameKey
        if case let .generate(field, needsAccount) = fill {
            credentials.appleAsk += 1
            suggesting = nil
            guard canGenerate(in: tab, host: host),
                  let origin = ApplePasswords.saveOrigin(for: tab.pageAddress) else { return }
            let list = Suggesting(tab: tab.id, spot: spot, logins: [], host: host, clear: false,
                                  generation: field, page: tab.pageAddress)
            guard needsAccount else { suggesting = list; return }
            // A nameless change has no new-account save path. Check that
            // the picker can offer an exact account before generating.
            guard tab.built?.window?.isKeyWindow == true else { return }
            let ask = credentials.appleAsk, apple = applePasswords
            Task { [weak self, weak tab] in
                let names = await apple.logins(for: host, tab: list.tab, forSaving: true) { [weak self, weak tab] in
                    self?.credentials.appleAsk == ask && tab?.built?.window?.isKeyWindow == true
                }
                guard let self, let tab, credentials.appleAsk == ask, tab.id == activeID, tab.pageAddress == list.page,
                      tab.built?.window?.isKeyWindow == true,
                      credentials.looked?.fill == fill, canGenerate(in: tab, host: host),
                      !ApplePasswords.updateAccounts(names, origin: origin).isEmpty else { return }
                var ready = list
                ready.shown = Date()
                ready.spot = self.credentials.field?.spot ?? spot
                suggesting = ready
            }
            return
        }
        if code {
            hangCodes(from: tab, spot, host: host, wide: wide)
            return
        }
        // Passwords only for a box that goes with one: a box for passkeys
        // alone has no password to put anywhere. A box that only might be a
        // sign-in's gets this host's own accounts, never the rest of the
        // site's: console.cloud.google.com's project name is not Gmail's.
        // A same-site sign-in frame of another host (#2320) is looked up by
        // its own host, as Chrome keys an iframe's accounts on the frame's
        // origin: a box there that only might be a sign-in gets that host's
        // own accounts, never the page's.
        let accountsHost = FormRelay.accountsHost(page: host, frame: tab.fieldFrameHost, signInFrame: tab.signInFrameFocused)
        var kept = prefs.fillsPasswords && passwords
            ? signIn.passwords.accounts(accountsHost, wide).filter { !inTheClear || $0.clear } : []
        // The account whose name the step before was sent with comes first:
        // the password page of a sign-in that asks for the name first.
        if let given = tab.givenName(),
           let at = kept.firstIndex(where: { $0.user.caseInsensitiveCompare(given) == .orderedSame }) {
            kept.insert(kept.remove(at: at), at: 0)
        }
        // All of them: a long list scrolls (#1215), and a cap left the
        // sixth account out of reach (#1525).
        let known = kept
        // A page waiting for a passkey has it under its sign-in's boxes, not
        // under a box for your address.
        let passkeys = fill == nil ? signIn.passkeys.offered(in: tab.built) : []
        // The Mac's Passwords app, when turned on: an https page of an
        // ordinary tab only, asked about by its own host. Paired, its names
        // join the list when the helper answers; not yet, a row offers to
        // connect.
        let appleHost = prefs.applePasswords && prefs.fillsPasswords && passwords
            ? ApplePasswords.offers(on: tab.pageAddress, privateTab: tab.shy) : nil
        let apple = applePasswords
        let connect = appleHost != nil && apple.state == .idle && applePairing?.tab != tab.id
        // Paired: the app's own row at the foot of a list that is up anyway.
        // Alone it waits for the helper's answer (lookUpApple), so a list
        // doesn't come up with it and then grow.
        let open = appleHost != nil && apple.state == .paired
        // Off, and nothing of Search's own for this site: the offer, once.
        // The row already up under this box stays up while it is there.
        let offer: String? = {
            if let up = suggesting, up.tab == tab.id, let site = up.appleOffer, site == Vault.registrable(host) { return site }
            return credentials.appleOffer.site(
                for: .init(page: tab.pageAddress, privateTab: tab.shy, frameHost: tab.fieldFrameHost,
                           passwords: passwords, kept: known.count),
                .init(appleOn: prefs.applePasswords, fills: prefs.fillsPasswords,
                      helper: ApplePasswordsOffer.benchHelper ?? ApplePasswordsOffer.helperHere,
                      testRun: Store.testing, benchAsks: ApplePasswordsOffer.benchAsks))
        }()
        credentials.appleAsk += 1
        // Asked only for the tab in front of you, in the window you are in.
        if let appleHost, apple.state == .paired, tab.built?.window?.isKeyWindow == true {
            lookUpApple(appleHost, in: tab, host: host, name: name, wide: wide)
        }
        // A box for a detail of yours: your card in Contacts, if turned on
        // and allowed.
        let box: Int? = switch fill {
        case .contact(_, let box), .card(_, let box): box
        case .generate, nil: nil
        }
        let contacts: [MeCard.Offer] = {
            guard case .contact(let kind, _) = fill else { return [] }
            let mine = prefs.fillsContacts && MeCard.allowed ? webServices.contacts().offers(for: kind) : []
            // Addresses saved in Search, never in a private tab.
            let saved = prefs.fillsCards && !tab.shy ? SavedAddress.offers(CardKeeper.shelf.addresses(), for: kind) : []
            return Array((mine + saved).prefix(6))
        }()
        // A card's box: the cards saved in Search, where CardGate allows
        // (never a private tab, an agent's, plain http, or a frame of
        // another site that is no known payment service's).
        let frame = tab.fieldFrame
        let cards: [SavedCard] = {
            guard case .card = fill, prefs.fillsCards, CardKeeper.usable,
                  CardGate.offers(page: tab.pageAddress, privateTab: tab.shy, agent: tab.agent,
                                  frame: Self.gateFrame(frame), extra: Store.testing ? CardGate.testPaymentOrigins : [],
                                  site: Vault.registrable)
            else { return [] }
            return CardKeeper.shelf.cards().filter { !$0.expiry.expired() }
        }()
        guard !known.isEmpty || !passkeys.isEmpty || connect || offer != nil || !contacts.isEmpty || !cards.isEmpty else {
            suggesting = nil
            return
        }
        let targetFrame = frame.flatMap { $0.isMainFrame ? nil : $0 }
        // What is under the pointer changed: the half second starts again.
        if let up = suggesting, up.tab == tab.id, up.logins == known, up.passkeys == passkeys, up.nameOnly == name,
           up.appleConnect == connect, up.appleOpen == open, up.apple.isEmpty, up.wide == wide, up.appleOffer == offer,
           up.contacts == contacts, up.box == box, up.cards == cards,
           Self.gateFrame(up.frame)?.origin == Self.gateFrame(targetFrame)?.origin,
           up.page == (contacts.isEmpty && cards.isEmpty ? nil : tab.pageAddress) {
            suggesting?.spot = spot
            suggesting?.frame = targetFrame
            suggesting?.typed = tab.fieldTyped
            return
        }
        suggesting = Suggesting(tab: tab.id, spot: spot, logins: known, passkeys: passkeys, host: host, clear: inTheClear,
                                nameOnly: name, appleHost: appleHost, appleConnect: connect, appleOpen: open,
                                appleOffer: offer, wide: wide,
                                contacts: contacts, cards: cards, frame: targetFrame, box: box,
                                page: contacts.isEmpty && cards.isEmpty ? nil : tab.pageAddress, typed: tab.fieldTyped)
        if let offer { credentials.appleOffer.shown(on: offer) }
    }

    private func canGenerate(in tab: Tab, host: String) -> Bool {
        prefs.generatesPasswords && prefs.fillsPasswords && appleSaveEnabled && !tab.agent &&
            ApplePasswords.saveOrigin(for: tab.pageAddress) != nil && !tab.shy &&
            applePasswords.state == .paired && passwordOffersEnabled(on: host)
    }

    func generatePassword() {
        guard let list = suggesting, let field = list.generation, let page = list.page,
              let tab = tabs.first(where: { $0.id == list.tab }), tab.id == activeID,
              Date().timeIntervalSince(list.shown) > 0.5 else { return }
        suggesting = nil
        guard tab.pageAddress == page, canGenerate(in: tab, host: list.host) else { return }
        guard let password = SecCreateSharedWebCredentialPassword() as String? else {
            announce("Couldn't generate a password")
            return
        }
        tab.fillGeneratedPassword(password, field: field, onlyOn: page) { [weak self] filled in
            if !filled { self?.announce("Check the password fields and the site's password rules") }
        }
    }

    /// The caret in a box for a verification code: the accounts the Mac's
    /// Passwords app keeps a code for hang from it, when it is turned on.
    /// Nothing of Search's own goes in such a box, and the offer to turn it
    /// on stays with sign-in boxes. `wide`: the box says it takes a code, so
    /// codes kept for a domain above this host may come (udg.edu's on
    /// adas.udg.edu, ApplePasswords.codeBelongs), and not paired yet a row offers
    /// to connect. Otherwise it is a guess: this host's codes alone, and no
    /// row of its own for a box that may be something else.
    private func hangCodes(from tab: Tab, _ spot: CGRect, host: String, wide: Bool) {
        credentials.appleAsk += 1
        guard prefs.applePasswords, prefs.fillsPasswords,
              let appleHost = ApplePasswords.offers(on: tab.pageAddress, privateTab: tab.shy)
        else {
            suggesting = nil
            return
        }
        let apple = applePasswords
        // Asked only for the tab in front of you, in the window you are in.
        // A test run has no such window, and no real helper to ask.
        if apple.state == .paired, tab.built?.window?.isKeyWindow == true || Store.testing {
            lookUpCodes(appleHost, in: tab, host: host, wide: wide)
        }
        guard wide, apple.state == .idle, applePairing?.tab != tab.id else {
            suggesting = nil
            return
        }
        let targetFrame = tab.fieldFrame.flatMap { $0.isMainFrame ? nil : $0 }
        suggesting = Suggesting(tab: tab.id, spot: spot, logins: [], host: host, clear: false,
                                appleHost: appleHost, appleConnect: true, frame: targetFrame)
    }

    /// Asks Apple's helper whose codes it keeps for the page, and hangs them
    /// from the box if the caret is still in it, on the same page.
    private func lookUpCodes(_ appleHost: String, in tab: Tab, host: String, wide: Bool) {
        let ask = credentials.appleAsk
        Task { [weak self] in
            guard let keeper = self?.applePasswords else { return }
            let found = await keeper.codes(for: appleHost, tab: tab.id) { [weak self] in
                self?.credentials.appleAsk == ask
            }
            guard let self, ask == credentials.appleAsk, let field = credentials.field, field.tab == tab.id, field.code, tab.id == activeID,
                  ApplePasswords.offers(on: tab.pageAddress, privateTab: tab.shy) == appleHost
            else { return }
            let codes = found.filter { ApplePasswords.codeBelongs($0.domain, to: appleHost, wide: wide) }
            guard !codes.isEmpty else { return }
            let targetFrame = tab.fieldFrame.flatMap { $0.isMainFrame ? nil : $0 }
            suggesting = Suggesting(tab: tab.id, spot: field.spot, logins: [], host: host, clear: false,
                                    codes: codes, appleHost: appleHost, wide: wide, frame: targetFrame)
        }
    }

    /// Asks Apple's helper for the names it keeps for the page, and adds
    /// them under the box if the caret is still in it, on the same page.
    private func lookUpApple(_ appleHost: String, in tab: Tab, host: String, name: Bool, wide: Bool) {
        let ask = credentials.appleAsk
        Task { [weak self] in
            // A page that moves the caret from box to box queues no backlog:
            // a question the caret has already left is never sent.
            guard let keeper = self?.applePasswords else { return }
            let found = await keeper.logins(for: appleHost, tab: tab.id) { [weak self] in
                self?.credentials.appleAsk == ask
            }
            guard let self, ask == credentials.appleAsk, let field = credentials.field, field.tab == tab.id, tab.id == activeID,
                  ApplePasswords.offers(on: tab.pageAddress, privateTab: tab.shy) == appleHost
            else { return }
            let mine = suggesting?.tab == tab.id ? suggesting?.logins ?? [] : []
            let apple = ApplePasswords.offered(found, to: FormRelay.accountsHost(page: appleHost, frame: tab.fieldFrameHost,
                                                                                  signInFrame: tab.signInFrameFocused),
                                               wide: wide, besides: mine)
            if mine.isEmpty { ApplePasswords.noteNoneOffered(found, offered: apple.count, wide: wide) }
            if var up = suggesting, up.tab == tab.id {
                guard !apple.isEmpty || !up.appleOpen else { return }
                up.apple = apple
                up.appleHost = appleHost
                up.appleConnect = false
                up.appleOpen = true
                // New rows under the pointer: the half second starts again.
                up.shown = Date()
                suggesting = up
            } else {
                // Nothing kept for the site, in either place: a box that is
                // clearly a sign-in's still gets the app's row, as under
                // Apple's extension, for a login kept under another site's
                // name. A box that only might be one gets nothing.
                guard !apple.isEmpty || wide else { return }
                let targetFrame = tab.fieldFrame.flatMap { $0.isMainFrame ? nil : $0 }
                suggesting = Suggesting(tab: tab.id, spot: field.spot, logins: [], host: host, clear: false,
                                        nameOnly: name, apple: apple, appleHost: appleHost, appleOpen: true,
                                        frame: targetFrame, typed: tab.fieldTyped)
            }
        }
    }
}
