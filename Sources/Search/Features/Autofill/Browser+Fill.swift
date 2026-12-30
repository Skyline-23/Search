import AutofillRules
import Combine
import WebKit

extension Browser {
    func finishFill(_ request: AnyPublisher<Bool, Never>, missing: String) {
        pageReads.observe(request) { result in
            result.sink { [weak self] worked in
                if !worked { self?.announce(missing) }
            }
        }
    }

    /// One of the rows from your card in Contacts: its details into the
    /// boxes of the form, if the page is still the one it was offered on.
    /// `alone` (shift held as it was clicked): into the box with the caret
    /// only.
    func choose(_ contact: MeCard.Offer, alone: Bool = false) {
        credentials.lowering?.cancel()
        guard let list = suggesting, let tab = tabs.first(where: { $0.id == list.tab }) else { return }
        guard Date().timeIntervalSince(list.shown) > 0.5 else { return }
        suggesting = nil
        guard let page = list.page, let origin = Tab.origin(of: page), Tab.origin(of: tab.pageAddress) == origin else { return }
        credentials.pickedInto = tab.id
        finishFill(tab.fillContact(contact.fields, alone: alone, box: list.box, onlyOn: page, flash: !self.prefs.motion.reduced),
                   missing: "Couldn't find the form's boxes anymore")
    }

    /// A frame as CardGate weighs it; nil for the page itself.
    static func gateFrame(_ frame: WKFrameInfo?) -> CardGate.Frame? {
        guard let frame, !frame.isMainFrame else { return nil }
        let origin = frame.securityOrigin
        return CardGate.Frame(scheme: origin.protocol, host: origin.host, port: origin.port)
    }

    /// One of the cards saved in Search, picked under a card box: the Mac's
    /// owner is asked (Touch ID or the Mac's password; a yes holds a minute
    /// for the site), the card read from the keychain, and only the details
    /// the box's form has boxes for go into the frame the list hung from,
    /// if it is still on the origin it was offered on. Never the security
    /// code. The number is let go of as soon as it is handed over.
    func choose(_ card: SavedCard) {
        credentials.lowering?.cancel()
        guard let list = suggesting, let tab = tabs.first(where: { $0.id == list.tab }) else { return }
        guard Date().timeIntervalSince(list.shown) > 0.5 else { return }
        suggesting = nil
        let frame = list.frame
        guard prefs.fillsCards, let page = list.page, let pageOrigin = Tab.origin(of: page),
              Tab.origin(of: tab.pageAddress) == pageOrigin, let host = page.host()?.lowercased(),
              pageServices.handlers.cardGate.offers(
                  page: page, privateTab: tab.shy, agent: tab.agent,
                  frame: Self.gateFrame(frame), site: PublicSuffix.domain
              )
        else { return }
        let origin = Self.gateFrame(frame)?.origin ?? pageOrigin
        credentials.pickedInto = tab.id
        let site = CardProof.Place.site(Vault.registrable(host))
        let proof = signIn.cards.proof.ask(site, reason: "fill your \(card.title)")
        let boxes = proof.compactMap { $0 }.filter { [weak self] _ in
            guard let self else { return false }
            return activeID == tab.id && tabs.contains(where: { $0 === tab }) && Tab.origin(of: tab.pageAddress) == pageOrigin
        }.flatMap { context in
            tab.cardKinds(box: list.box, frame: frame, origin: origin).map { (context, $0) }
        }
        // The document, active tab, settings or approval can change while
        // WebKit finds the fields. Check them again before reading a number.
        let fill = boxes.flatMap { [weak self] context, kinds -> AnyPublisher<Int, Never> in
            guard let self, prefs.fillsCards, activeID == tab.id, tabs.contains(where: { $0 === tab }),
                  Tab.origin(of: tab.pageAddress) == pageOrigin, signIn.cards.proof.fresh(site) === context,
                  pageServices.handlers.cardGate.offers(
                      page: tab.pageAddress, privateTab: tab.shy, agent: tab.agent,
                      frame: Self.gateFrame(frame), site: PublicSuffix.domain
                  )
            else { return Empty().eraseToAnyPublisher() }
            guard !kinds.isEmpty else { return Just(0).eraseToAnyPublisher() }
            guard let secret = signIn.cards.shelf.secret(of: card.id, context: context) else {
                announce("The keychain didn't hand the card over")
                return Empty().eraseToAnyPublisher()
            }
            return tab.fillCard(secret.fields(for: Set(kinds)), box: list.box, frame: frame,
                                origin: origin, flash: !self.prefs.motion.reduced)
        }
        pageReads.observe(fill) { result in
            result.sink { [weak self] filled in
                if filled <= 0 { self?.announce("Couldn't find the card's boxes anymore") }
            }
        }
    }

    /// One of the Passwords app's accounts, picked by name. Its password is
    /// asked for now (macOS may want Touch ID), put into the page if it is
    /// still the page it was asked for, and not kept.
    func choose(_ apple: AppleLogin) {
        credentials.lowering?.cancel()
        guard let list = suggesting, let tab = tabs.first(where: { $0.id == list.tab }), let appleHost = list.appleHost else { return }
        guard Date().timeIntervalSince(list.shown) > 0.5 else { return }
        suggesting = nil
        let frame = list.frame
        guard ApplePasswords.offers(on: tab.pageAddress, privateTab: tab.shy) == appleHost,
              ApplePasswords.belongs(apple.sites, to: appleHost),
              frame.map({ FormRelay.sameSiteFrame(scheme: $0.securityOrigin.protocol, host: $0.securityOrigin.host, as: tab.pageAddress) }) ?? true
        else { return }
        credentials.pickedInto = tab.id
        if list.nameOnly {
            finishFill(tab.fillName(apple.user, in: frame),
                       missing: "Couldn't find the sign-in fields anymore")
            return
        }
        Task { [weak self] in
            guard let keeper = self?.applePasswords else { return }
            let found = await keeper.password(for: apple.user, host: appleHost, tab: tab.id)
            guard let self else { return }
            guard let found else {
                announce("Apple Passwords didn't hand that password over")
                return
            }
            // Touch ID can take a while: the page must still be the one
            // asked for, in front, and the account still this site's.
            guard tabs.contains(where: { $0 === tab }), tab.id == activeID,
                  ApplePasswords.offers(on: tab.pageAddress, privateTab: tab.shy) == appleHost,
                  ApplePasswords.belongs(found.sites, to: appleHost),
                  frame.map({ FormRelay.sameSiteFrame(scheme: $0.securityOrigin.protocol, host: $0.securityOrigin.host, as: tab.pageAddress) }) ?? true
            else { return }
            tab.appleFill = AppleFill(host: appleHost, user: apple.user, password: found.password)
            // Over https only, on that host (just checked), and in the page
            // or same-site frame at that very origin, port and all (Tab.fill).
            finishFill(tab.fill(user: apple.user, password: found.password, apple: true, onlyOn: tab.pageAddress, in: frame),
                       missing: "Couldn't find the sign-in fields anymore")
        }
    }

    /// One of the Passwords app's verification codes, picked by its account.
    /// It is asked for now (macOS may want Touch ID), put into the page if it
    /// is still the page it was asked for, and not kept.
    func choose(_ code: AppleCode) {
        credentials.lowering?.cancel()
        guard let list = suggesting, let tab = tabs.first(where: { $0.id == list.tab }), let appleHost = list.appleHost else { return }
        guard Date().timeIntervalSince(list.shown) > 0.5 else { return }
        suggesting = nil
        let frame = list.frame
        guard ApplePasswords.offers(on: tab.pageAddress, privateTab: tab.shy) == appleHost,
              ApplePasswords.codeBelongs(code.domain, to: appleHost, wide: list.wide),
              frame.map({ FormRelay.sameSiteFrame(scheme: $0.securityOrigin.protocol, host: $0.securityOrigin.host, as: tab.pageAddress) }) ?? true
        else { return }
        credentials.pickedInto = tab.id
        Task { [weak self] in
            guard let keeper = self?.applePasswords else { return }
            let value = await keeper.code(of: code, host: appleHost, tab: tab.id)
            guard let self else { return }
            guard let value else {
                announce("Apple Passwords didn't hand that code over")
                return
            }
            // Touch ID can take a while: the page must still be the one
            // asked for, and in front.
            guard tabs.contains(where: { $0 === tab }), tab.id == activeID,
                  ApplePasswords.offers(on: tab.pageAddress, privateTab: tab.shy) == appleHost,
                  frame.map({ FormRelay.sameSiteFrame(scheme: $0.securityOrigin.protocol, host: $0.securityOrigin.host, as: tab.pageAddress) }) ?? true,
                  let page = tab.pageAddress
            else { return }
            finishFill(tab.fillCode(value, onlyOn: page, in: frame),
                       missing: "Couldn't find the box for the code anymore")
        }
    }

    /// One of the accounts in the list, picked by name.
    func choose(_ login: Kept) {
        credentials.lowering?.cancel()
        guard let list = suggesting, let tab = tabs.first(where: { $0.id == list.tab }) else { return }
        guard Date().timeIntervalSince(list.shown) > 0.5 else { return }
        suggesting = nil
        // The tab may have gone somewhere else while the list was up: a
        // redirect, a script. What was offered for one site is never put
        // into another's page.
        let frame = list.frame
        guard curtain.host(of: tab.pageAddress) == list.host,
              (tab.pageAddress?.scheme?.lowercased() == "http") == list.clear,
              frame.map({ FormRelay.sameSiteFrame(scheme: $0.securityOrigin.protocol, host: $0.securityOrigin.host, as: tab.pageAddress) }) ?? true
        else { return }
        credentials.pickedInto = tab.id
        // A first step: the name alone, the password waits for its page.
        if list.nameOnly {
            finishFill(tab.fillName(login.user, in: frame),
                       missing: "Couldn't find the sign-in fields anymore")
            return
        }
        // Asked for Touch ID first, when Settings says so (idea 993): the
        // secret is not even read until the owner has said yes, and a
        // cancel fills nothing.
        guard prefs.asksBeforeFilling else {
            fill(login, into: tab, host: list.host, clear: list.clear, frame: frame)
            return
        }
        guard credentials.filling == nil else { return }
        let request = CredentialSession.FillRequest()
        let host = list.host, clear = list.clear
        credentials.filling = request
        request.proof = signIn.passwords.ask(host, tab.shy).first()
            .sink { [weak self, weak tab, weak request] ok in
                guard let self, let request, self.credentials.filling === request else { return }
                self.credentials.filling = nil
                guard ok, let tab else { return }
                self.fill(login, into: tab, host: host, clear: clear, frame: frame)
            }
    }

    /// A kept account's password into the page it was picked for: read from
    /// the keychain now, once it is picked (see `Vault.kept(for:)`). Asked
    /// again whether the tab is still on that site, since the Touch ID
    /// question may have stood a while; a page that moved on gets nothing.
    private func fill(_ kept: Kept, into tab: Tab, host: String, clear: Bool, frame: WKFrameInfo? = nil) {
        guard tabs.contains(where: { $0.id == tab.id }), curtain.host(of: tab.pageAddress) == host,
              (tab.pageAddress?.scheme?.lowercased() == "http") == clear,
              frame.map({ FormRelay.sameSiteFrame(scheme: $0.securityOrigin.protocol, host: $0.securityOrigin.host, as: tab.pageAddress) }) ?? true
        else { return }
        guard let login = signIn.passwords.login(kept) else {
            announce("The keychain refused it")
            return
        }
        let filling = tab.fill(user: login.user, password: login.password, onlyOn: tab.pageAddress, in: frame)
        pageReads.observe(filling) { result in
            result.sink { [weak self, passwords = signIn.passwords] worked in
                guard worked else {
                    self?.announce("Couldn't find the sign-in fields anymore")
                    return
                }
                passwords.touch(kept)
            }
        }
    }

    /// One of the passkeys in the list: the Mac's sheet for it, and the
    /// page's request answered with it.
    func choose(_ passkey: Passkeys.Offered) {
        credentials.lowering?.cancel()
        guard let list = suggesting, let tab = tabs.first(where: { $0.id == list.tab }), let web = tab.built else { return }
        guard Date().timeIntervalSince(list.shown) > 0.5 else { return }
        suggesting = nil
        guard curtain.host(of: tab.pageAddress) == list.host,
              (tab.pageAddress?.scheme?.lowercased() == "http") == list.clear
        else { return }
        credentials.pickedInto = tab.id
        signIn.passkeys.sign(in: web, with: passkey.id)
    }

    /// Escape: the list goes, and stays away while the caret stays in the
    /// box, a lookup still underway included.
    func dropChoice() {
        guard let id = suggesting?.tab ?? credentials.field?.tab else { return }
        if suggesting?.lit != nil { suggesting?.lit = nil }
        accountsAway = AccountsAway(tab: id, visit: tabs.first { $0.id == id }?.fieldVisit)
    }

    /// ↓ or ↑ while the list hangs from the box the caret is in: the row lit
    /// moves, as in Safari. ↓ from the box lights the first; ↑ from the first
    /// goes back to the box, nothing lit; ↓ on the last stays there. Put
    /// away with Escape, ↓ brings the list back, nothing lit. False when the
    /// key isn't the list's: no list, or ↑ with nothing lit, which stays the
    /// page's.
    func moveChoice(by step: Int) -> Bool {
        guard var list = suggesting, list.tab == activeID else { return false }
        let count = list.choices.count
        guard count > 0 else { return false }
        if accountsAway?.tab == list.tab {
            guard step > 0 else { return false }
            suggesting?.shown = Date()
            accountsAway = nil
            return true
        }
        switch (list.lit, step > 0) {
        case (nil, true): list.lit = 0
        case (nil, false): return false
        case (let at?, true): list.lit = min(at + 1, count - 1)
        case (let at?, false): list.lit = at > 0 ? at - 1 : nil
        }
        suggesting = list
        return true
    }

    /// Return on the row lit: as a click on it. `alone` (⇧ held) puts one of
    /// your card's rows into the box alone, as a shift-click does. False with
    /// nothing lit: Return is the page's, and sends its form.
    func takeLitChoice(alone: Bool = false) -> Bool {
        guard var list = suggesting, list.tab == activeID, accountsAway?.tab != list.tab, let at = list.lit, list.choices.indices.contains(at) else { return false }
        // Come to with the arrows: chosen, not a click already on its way
        // when the list came up, which the half second is there to refuse.
        list.shown = .distantPast
        suggesting = list
        switch list.choices[at] {
        case .passkey(let passkey): choose(passkey)
        case .login(let login): choose(login)
        case .apple(let login): choose(login)
        case .code(let code): choose(code)
        case .connect: connectApplePasswords()
        case .generate: generatePassword()
        case .openApp: openApplePasswordsApp()
        case .offer: useApplePasswords()
        case .contact(let contact): choose(contact, alone: alone)
        case .card(let card): choose(card)
        }
        return true
    }
}
