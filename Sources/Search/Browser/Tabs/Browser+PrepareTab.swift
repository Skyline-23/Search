import Foundation
import Combine

extension Browser {
    func prepare(_ tab: Tab) {
        tab.delegate = self
        // What this window listens to in the tab goes with the tab, not with
        // the window: kept in the window's own set, every tab closed over a
        // week of use left its sinks behind (about a kilobyte each), and a tab
        // moved to another window went on being heard by the first. A tab
        // prepared again listens once.
        tab.subscriptions.removeAll()
        armSwipeClose(tab)
        // With two pages up, the keys going to the other one — Tab walked
        // past the last field of this one — make it the focused page, so the
        // outline, ⌘L and the site card follow what is being typed into.
        tab.onKeys = { [weak self] tab in
            guard let self, let pair = activeSplit, pair.contains(tab.id), activeID != tab.id else { return }
            focusPane(tab)
        }
        tab.onLink = { [weak self] tab, address in
            guard let self, prefs.showsLinks, visibleTabIDs.contains(tab.id) else { return }
            linkStatus.show(address, over: tab.built)
        }
        tab.onPick = { [weak self] tab, veil in
            guard let self, let host = curtain.host(of: tab.address) else { return }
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
                guard let self, let tab else { return }
                guard shows else { return announce("Hidden — ⌘Z puts it back") }
                if let veil = curtain.veils(on: host).first(where: { $0.selector == selector }) {
                    curtain.restore(veil, on: host)
                }
                reveil(host)
                announce(Self.keptOnScreen)
            }
        }
        tab.onShape = { [weak self] tab, veil in
            guard let self, let host = curtain.host(of: tab.address) else { return }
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
        tab.onPickEnd = { [weak self] tab in
            guard let self, picking === tab else { return }
            veiling = false
            picking = nil
        }
        tab.onImageMenu = { [weak self] tab, url in self?.showImageMenu(for: tab, at: url) }
        tab.onPictureItems = { [weak self] tab, url in self?.pictureItems(for: tab, at: url) ?? [] }
        tab.onImageItem = { [weak self] tab, url, copy in
            guard let self, let web = tab.built else { return }
            if copy { copyImage(at: url, in: tab) } else { downloadImage(at: url, from: web) }
        }
        tab.searchName = { [weak self] in self.map { $0.prefs.engine.name(custom: $0.prefs.customEngine) } }
        tab.onBookmark = { [weak self] tab in self?.bookmark(tab) }
        tab.groundTitle = { [weak self] tab in self?.groundTitle(tab) }
        tab.onGround = { [weak self] tab in self?.toggleGround(tab) }
        tab.isKept = { [weak self] tab in self.flatMap { browser in tab.address.map(browser.bookmarks.contains) } ?? false }
        tab.onSearch = { [weak self] tab, text in
            guard let self, let url = self.searchURL(for: text) else { return }
            // From a private tab, the search is private too (see open(_:foreground:atEnd:from:)).
            self.open(url, foreground: true, from: tab)
        }
        // Go to a selected address: a new tab in front, as Search with
        // opens its search, private from a private tab.
        tab.onGoTo = { [weak self] tab, url in self?.open(url, foreground: true, from: tab) }
        tab.onOpenHistory = { [weak self] tab, url, foreground in
            _ = self?.openHistoryURL(url, from: tab, foreground: foreground)
        }
        tab.onStoreAdd = { [weak self] tab in self?.addFromStore(tab) }
        // The middle button on a link opens it beside the tab you are on, as
        // it does in every other browser (see MiddleRelay).
        // From a private tab, the new one is private too, as for ⌘-click.
        // With Settings › Keyboard & Mouse › Peek at a link on Middle-click,
        // a plain middle click peeks instead (#2613); ⇧ still opens in front.
        // A ⌘-click may start a group of its own (Group ⌘-clicked links).
        tab.onLinkClick = { [weak self] tab, url, click in
            guard let self else { return }
            if click == .middle, self.middlePeeks(url, from: tab, front: false) { return }
            self.openClicked(url, click: click, from: tab, view: tab.built)
        }
        tab.onCross = { [weak self] tab, url in self?.replace(tab, going: url) }
        tab.onFileLink = { [weak self] tab, url, blank in
            if blank { self?.open(url, foreground: true, from: tab) } else { tab.go(to: url) }
        }

        // The caret in a sign-in box: the accounts kept for this site hang
        // from the box, and go when the caret does. Nothing is filled on
        // its own — the way Safari does it, and what a person expects.
        tab.onField = { [weak self] tab, spot, passwords, name, wide, code, fill in
            self?.hang(from: tab, spot, passwords: passwords, name: name, wide: wide, code: code, fill: fill)
        }
        tab.onCodeFocus = { [weak self] tab, frame, field in
            guard let self, let web = tab.built else { return }
            let window = web.window
            let focused = !isPopup && window?.isKeyWindow == true && window?.firstResponder === web
            let target = MessageCodeTarget(tab: tab.id, active: activeID, document: tab.documentGeneration,
                                           committed: tab.committed, field: field, enabled: focused && prefs.offersMessageCodes,
                                           privateTab: tab.shy, agent: tab.agent)
            web.updateMessageCodeHint(target, frame: frame) { [weak self, weak tab, weak web] in
                guard let self, let tab, let web, let target else { return false }
                return prefs.offersMessageCodes && !tab.agent && !tab.shy && activeID == tab.id &&
                    tab.built === web && web.url == target.page && tab.committed == target.page &&
                    tab.documentGeneration == target.document && tab.codeFieldID == target.field &&
                    web.hasOnlySecureContent
            }
        }

        tab.onCredentials = { [weak self] tab, login, appleOrigin, updateOnly, asksName in
            // an extension's own page isn't a site: Bitwarden's unlock pin was offered as its password.
            // Nor a sign-in a coding agent sent: it is not yours to keep.
            guard let self, !login.password.isEmpty, !tab.shy, !tab.agent,
                  tab.address.flatMap(Browser.extensionHost(of:)) == nil, passwordOffersEnabled(on: login.host)
            else { return }
            // Just filled from the Passwords app: it is kept there already.
            if tab.appleFill?.matches(host: login.host, user: login.user, password: login.password) == true { return }
            credentials.offerRevision += 1
            if appleSaveEnabled {
                var apple = login
                if asksName { apple.user = "" }
                if let appleOrigin { offerAppleSave(apple, origin: appleOrigin, tabID: tab.id, updateOnly: updateOnly) }
                return
            }
            guard !updateOnly else { return }
            let known = signIn.library.exact(login.host)
            let account = known.first { $0.user == login.user }
            // Nothing to ask about one that is already known. Only that
            // account's secret is read, not every one kept for the site.
            if var same = account.flatMap(signIn.passwords.login), Vault.same(same.password, login.password) {
                // Where it was last used is where it is offered from now on.
                same.clear = login.clear
                signIn.library.touch(same)
                return
            }
            let offer = Offer(
                login: login,
                changed: account != nil
            )
            guard offering != offer else { return }
            offering = offer
        }
        tab.onCardSent = { [weak self] tab, host, fields in
            self?.cardSent(from: tab, site: host, fields)
        }
        tab.onPickTrouble = { [weak self] _, reason in
            self?.announce("Couldn't hide that — \(reason)")
        }

        // The line at the bottom doubles as the zoom read-out: it keeps being
        // rewritten while you pinch and fades a moment after you stop.
        tab.onZoom = { [weak self] _, value in
            guard let self else { return }
            let percent = Int((value * 100).rounded())
            guard percent != zoomShown else { return }
            zoomShown = percent
            announce("\(percent)%")
        }

        // What plays, and what the player paused, for the player at the foot
        // of the sidebar (Player.swift).
        Publishers.CombineLatest(tab.$noisy.removeDuplicates(), tab.$stilled.removeDuplicates())
            .dropFirst()
            .sink { [weak self, weak tab] noisy, stilled in
                guard let self, let tab else { return }
                heard(tab, noisy: noisy, stilled: stilled)
            }
            .store(in: &tab.subscriptions)

        // A page's title lands a beat after the page itself, and a history
        // entry that only ever holds an address is half a memory.
        // Anywhere a tab lands is worth remembering for next launch.
        tab.$address
            .dropFirst()
            .sink { [weak self] _ in self?.rememberSession() }
            .store(in: &tab.subscriptions)

        // When the front tab leaves or returns to blank, the window's chrome
        // (such as a Home background behind the sidebar) follows it (#1807).
        Publishers.CombineLatest(tab.$address.map { $0 == nil }, tab.$page.map { $0 == nil })
            .map { $0 && $1 }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self, weak tab] _ in
                guard let self, let tab, tab.id == activeID else { return }
                objectWillChange.send()
            }
            .store(in: &tab.subscriptions)

        tab.$muted
            .dropFirst()
            .sink { [weak self] _ in self?.rememberSession() }
            .store(in: &tab.subscriptions)

        // Named or grouped here: so in the other windows, with Same tabs in
        // every window on (Twins.swift). Nothing otherwise.
        tab.$name.dropFirst().map { _ in () }
            .merge(with: tab.$groupID.dropFirst().map { _ in () })
            .sink { [weak self] in self?.twinsSoon() }
            .store(in: &tab.subscriptions)

        tab.$title
            .dropFirst()
            .sink { [weak self, weak tab] title in
                // A translated title is the page's in your words, not its own:
                // history keeps the page's (Translate.swift).
                guard let tab, !tab.shy, tab.translator == nil, let url = tab.address else { return }
                self?.history(of: tab).retitle(url, title)
            }
            .store(in: &tab.subscriptions)
    }
}
