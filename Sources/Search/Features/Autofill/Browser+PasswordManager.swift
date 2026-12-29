import Combine
import AppKit

extension Browser {
    // The list of what is kept.

    /// Passwords, in a tab. The list is read again each time it is asked for.
    var managing: Bool {
        get { pageTab(.passwords) != nil }
        set { if newValue { show(InternalPage(.passwords)) } else { putAway(.passwords) } }
    }

    func keep(host: String, user: String, password: String) {
        guard signIn.library.save(Login(host: host, user: user, password: password)) else {
            announce("The keychain refused it")
            return
        }
        passwordList.changed()
        announce("Kept for \(host)")
    }

    func forget(_ login: Kept) {
        _ = signIn.library.forget(login)
        passwordList.changed()
    }

    /// The panel's Remove All…, or Remove N… while its search narrows the
    /// list: every account the list shows, out of the keychain, once asked.
    /// Only what is shown, so a search for one site never takes the rest
    /// with it. For moving what is kept to a manager of one's own: all at
    /// once, rather than one Remove at a time (#469). Asked, then proved the
    /// way showing one is, since it can't be undone; Return is Cancel's.
    func forgetShown() {
        let shown = passwordList.sites.flatMap(\.logins)
        guard !shown.isEmpty, !passwordList.forgetting else { return }
        let count = shown.count
        let many = count == 1 ? "1 password" : "\(count) passwords"
        let questions = windows.questions
        let choice = questions.sure(
            count == 1 ? "Remove 1 Password?" : "Remove \(count) Passwords?",
            detail: "They're taken out of your keychain. Only the passwords Search keeps are removed: password managers, other apps and other browsers keep theirs. This can't be undone.",
            confirm: "Remove",
            returnCancels: true
        )
        questions.replies.observe(choice) { answer in
            answer.sink { [weak self] in
                guard let self else { return }
                let library = self.signIn.library
                self.credentials.removing = library.prove("remove \(many)").first().sink { [weak self] ok in
                    guard ok, let self, !self.passwordList.forgetting else { return }
                    // A keychain delete is a few milliseconds, a few hundred of
                    // them a second: off the main thread, as imports are (#380).
                    self.passwordList.forgetting = true
                    DispatchQueue.global(qos: .userInitiated).async {
                        // Counted as the keychain answers, not as asked: one
                        // it kept is not reported gone.
                        let gone = shown.filter { library.forget($0) }.count
                        DispatchQueue.main.async {
                            self.passwordList.forgetting = false
                            self.passwordList.changed()
                            let removed = gone == 1 ? "1 password" : "\(gone) passwords"
                            self.announce(gone == count ? "Removed \(removed)"
                                : gone == 0 ? "The keychain refused them"
                                : "Removed \(gone) of \(many)")
                        }
                    }
                }
            }
        }
    }

    /// A password copied is asked for the way one shown is. It goes on this
    /// Mac's clipboard only, not to your other devices', marked concealed
    /// and transient, which is what clipboard managers go by to keep it out
    /// of their history, and it is taken off again after a minute and a
    /// half unless something else has been copied since.
    func copy(_ login: Kept) {
        credentials.copying = signIn.library.prove("copy the password for \(login.host)").first().sink { [weak self] ok in
            guard ok, let self else { return }
            // Read here, once the Mac has said who this is: what the panel
            // drew its list from holds no secrets.
            guard let password = self.signIn.library.secret(of: login) else {
                self.announce("The keychain refused it")
                return
            }
            copySecret(password)
            announce("Password copied")
        }
    }

    func copyBenchToken() {
        guard let token = automation.bench.token else {
            announce("The bench isn't listening")
            return
        }
        copySecret(token)
        announce("Bench token copied")
    }

    private func copySecret(_ secret: String) {
        let board = pageServices.clipboard.board
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(secret, forType: .string)
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let copied = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
            if board.changeCount == copied { board.clearContents() }
        }
    }
}
