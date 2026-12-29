import WebKit

extension Browser {
    enum PasswordDestination: Equatable {
        case search
        case apple(origin: String, tab: Tab.ID)
    }

    struct Offer: Equatable {
        let login: Login
        /// The same account is already kept, with a different password.
        let changed: Bool
        var destination: PasswordDestination = .search
        var accounts: [String] = []
        var needsUsername: Bool {
            if case .apple = destination { return !changed && login.user.isEmpty }
            return false
        }
    }

    struct Suggesting: Equatable {
        let tab: Tab.ID
        var spot: CGRect
        /// Without secrets: one is read only for the account picked.
        let logins: [Kept]
        /// The Mac's passkeys for a page waiting for one under its field.
        var passkeys: [Passkeys.Offered] = []
        /// The page the list was made for: its site, and whether it came in
        /// the clear. A click fills only a page that still is that one.
        let host: String
        let clear: Bool
        /// Hung from a first step's name box: a pick puts in the name alone.
        var nameOnly = false
        var generation: String?
        /// Accounts from the Mac's Passwords app (ApplePasswords.swift),
        /// names only, and the page host they were asked for. Set when the
        /// helper answers, after the list is up.
        var apple: [AppleLogin] = []
        /// Under a box for a verification code: the accounts the Mac's
        /// Passwords app keeps a code for, without the codes.
        var codes: [AppleCode] = []
        var appleHost: String?
        /// Apple Passwords is on but not paired: a row to connect.
        var appleConnect = false
        /// Paired: "Open Passwords App" at the foot, to look the site up in
        /// the app, as Apple's extension offers.
        var appleOpen = false
        /// Apple Passwords is off and Search keeps nothing for this site: a
        /// quiet row at the bottom offers it, once (ApplePasswordsOffer). The
        /// site it is counted against.
        var appleOffer: String?
        /// When it came up. A page can put the caret in a sign-in box
        /// itself, an invisible one under the pointer included: a click that
        /// was already on its way is not a choice, so the list takes none for
        /// its first half second, as Chrome's does.
        var shown = Date()
        /// Hung from a box that is clearly a sign-in's, with the site's
        /// other hosts' accounts; false: this host's alone.
        var wide = true
        /// Hung from a box for your name, email, phone or address: your
        /// card in Contacts (MeCard), a row per address, email or number.
        var contacts: [MeCard.Offer] = []
        /// Hung from a payment card's box: the cards saved in Search,
        /// without a number (Cards.swift).
        var cards: [SavedCard] = []
        /// The frame that box is in (nil: the page), the only one a pick fills.
        var frame: WKFrameInfo?
        /// For those: the page's number for the box, and the page they were
        /// offered on, which a pick has to find still up, origin and all.
        var box: Int?
        var page: URL?
        /// The row ↓ and ↑ have come to (`choices`, counted from 0), which
        /// Return takes as a click on it. None until an arrow is pressed:
        /// Return is the page's until then.
        var lit: Int?
        /// What is typed in the name box so far: only the accounts whose
        /// name has it are rows (`choices`), those that start with it first.
        /// It used to be ignored, so a site with many accounts, Apple
        /// Passwords' above all, offered every one of them however much was
        /// typed.
        var typed = ""
    }

    /// The list as it is drawn: none while what is typed leaves it no row,
    /// so it comes back as a letter is taken away rather than going for good.
    /// None either while Escape has put it away (`accountsAway`).
    var suggestionShown: Suggesting? {
        suggesting.flatMap { $0.choices.isEmpty || $0.tab == accountsAway?.tab ? nil : $0 }
    }

    struct AccountsAway: Equatable {
        let tab: Tab.ID
        let visit: String?
    }

    /// A registration can omit its username. Resolve the supplied name
    /// under the original origin before asking to save or update.
    func identifyAppleAccount(_ name: String, for offer: Offer) {
        let user = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard offering == offer, offer.needsUsername, !user.isEmpty,
              case let .apple(origin, tab) = offer.destination, appleSaveEnabled,
              passwordOffersEnabled(on: offer.login.host) else { return }
        var login = offer.login
        login.user = user
        dropOffer()
        credentials.offerRevision += 1
        offerAppleSave(login, origin: origin, tabID: tab)
    }

    /// Choosing a target only prepares the confirmation. A stale menu
    /// must not act on a later submission.
    func selectAppleAccount(_ user: String, for offer: Offer) {
        guard offering == offer, offer.changed, case .apple = offer.destination,
              let account = offer.accounts.first(where: { $0.utf8.elementsEqual(user.utf8) }) else { return }
        var login = offer.login
        login.user = account
        offering = Offer(login: login, changed: true, destination: offer.destination)
    }

    func keepOffer(_ expected: Offer? = nil) {
        guard let offer = offering, !offer.needsUsername, offer.accounts.isEmpty,
              expected.map({ $0 == offer }) ?? true else { return }
        if case let .apple(origin, tab) = offer.destination {
            keepAppleOffer(offer.login, origin: origin, tab: tab, updating: offer.changed)
            return
        }
        dropOffer()
        var login = offer.login
        login.used = Date()
        guard signIn.library.save(login) else {
            announce("The keychain refused it")
            return
        }
        passwordList.changed()
        announce(offer.changed ? "Password updated for \(login.host)" : "Password saved for \(login.host)")
    }

    private func keepAppleOffer(_ login: Login, origin: String, tab: Tab.ID, updating: Bool) {
        guard appleSaveEnabled, passwordOffersEnabled(on: login.host) else {
            dropOffer()
            return
        }
        let apple = applePasswords
        guard apple.state == .paired else { return }
        let revision = credentials.offerRevision
        dropOffer()
        Task { [weak self] in
            do {
                let result = try await apple.saveLogin(user: login.user, password: login.password,
                                                       origin: origin, tab: tab, updating: updating) { [weak self] in
                    guard let self, !retired else { return false }
                    return appleSaveEnabled && passwordOffersEnabled(on: login.host)
                }
                switch result {
                case .saved: self?.announce(updating ? "Updated in Apple Passwords" : "Saved to Apple Passwords")
                case .accountChanged: self?.announce("Account changed. Check Apple Passwords.")
                case .alreadyExists:
                    // The account may have appeared while the person paired.
                    // A click on Save isn't consent to replace it.
                    guard let self, credentials.offerRevision == revision else { return }
                    if updating {
                        announce("Couldn't update this account. Check Apple Passwords.")
                    } else {
                        offerAppleSave(login, origin: origin, tabID: tab, updateOnly: true)
                    }
                case .unconfirmed: self?.announce("Couldn't confirm the save. Check Apple Passwords.")
                }
            } catch is CancellationError {
                return
            } catch {
                let detail = apple.state == .paired
                    ? ApplePasswords.words(for: error) : "Connect again in Settings › Passwords"
                self?.announce("Couldn't save to Apple Passwords. \(detail)")
            }
        }
    }

    func dropOffer() {
        offering = nil
        credentials.appleOfferExpiry = nil
    }

    var appleSaveEnabled: Bool {
        if #available(macOS 15.4, *) { return prefs.applePasswords && prefs.savesToApplePasswords }
        return false
    }

    func passwordOffersEnabled(on host: String) -> Bool {
        guard prefs.savesPasswords, !signIn.library.isNever(host) else { return false }
        if #available(macOS 15.4, *), Extensions.of(profileID).passwordSavingTakenBy != nil { return false }
        return true
    }

    func offerAppleSave(_ login: Login, origin: String, tabID: Tab.ID, updateOnly: Bool = false) {
        guard let host = URL(string: origin)?.host() else { return }
        if !updateOnly && login.user.isEmpty {
            showAppleOffer(Offer(login: login, changed: false, destination: .apple(origin: origin, tab: tabID)))
            return
        }
        let revision = credentials.offerRevision
        let apple = applePasswords
        Task { [weak self] in
            let names = await apple.logins(for: host, tab: tabID, forSaving: true) { [weak self] in
                self?.credentials.offerRevision == revision && self?.appleSaveEnabled == true
            }
            guard let self, !retired, credentials.offerRevision == revision, appleSaveEnabled,
                  passwordOffersEnabled(on: login.host) else { return }
            let updating = updateOnly || names.contains { $0.user == login.user }
            var accounts: [String] = []
            if login.user.isEmpty {
                accounts = ApplePasswords.updateAccounts(names, origin: origin)
                guard !accounts.isEmpty else {
                    announce("No matching account in Apple Passwords.")
                    return
                }
            } else if updating && !ApplePasswords.canUpdate(names, user: login.user, origin: origin) {
                if updateOnly { announce("Check this account in Apple Passwords.") }
                return
            }
            let offer = Offer(login: login, changed: updating, destination: .apple(origin: origin, tab: tabID),
                              accounts: accounts)
            showAppleOffer(offer)
        }
    }

    private func showAppleOffer(_ offer: Offer) {
        guard offering != offer else { return }
        offering = offer
        // Enough time to connect in Settings, even if the form is gone.
        let expiry = UUID()
        credentials.appleOfferExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, credentials.appleOfferExpiry == expiry else { return }
            if case .apple = offering?.destination { dropOffer() }
        }
    }

    /// Never for this site. Some sites you sign into on purpose with nothing
    /// you want remembered.
    func neverOffer() {
        guard let offer = offering else { return }
        signIn.library.exclude([offer.login.host])
        dropOffer()
        announce("Never for \(offer.login.host)")
    }
}
