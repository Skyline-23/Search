import WebKit

extension Browser {
    func updateCodeFocus(in tab: Tab, frame: WKFrameInfo, field: String?) {
        guard let web = tab.built else { return }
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

    func consider(_ submission: PageFormSession.Offer, from tab: Tab) {
        let login = submission.login
        // An extension's own page isn't a site: Bitwarden's unlock pin was offered as its password.
        // Nor a sign-in a coding agent sent: it is not yours to keep.
        guard !login.password.isEmpty, !tab.shy, !tab.agent,
              tab.address.flatMap(Browser.extensionHost(of:)) == nil, passwordOffersEnabled(on: login.host)
        else { return }
        // Just filled from the Passwords app: it is kept there already.
        if tab.appleFill?.matches(host: login.host, user: login.user, password: login.password) == true { return }
        credentials.offerRevision += 1
        if appleSaveEnabled {
            var apple = login
            if submission.asksName { apple.user = "" }
            if let origin = submission.appleOrigin {
                offerAppleSave(apple, origin: origin, tabID: tab.id, updateOnly: submission.updateOnly)
            }
            return
        }
        guard !submission.updateOnly else { return }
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
}
