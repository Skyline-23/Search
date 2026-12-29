import WebKit

/// The three sources under a sign-in field. The window owns its list and
/// pending picks. The connections can outlive it, so closing one window
/// must not disconnect another or forget its passkey request.
struct SignInServices {
    let passwords: Passwords
    let apple: ApplePasswords
    let passkeys: any PasskeySuggestions

    /// Listing names never reads a secret. Keep the read separate from
    /// the prompt so the browser can check the destination again in between.
    struct Passwords {
        let accounts: (String, Bool) -> [Kept]
        let ask: @MainActor (String, Bool, @escaping (Bool) -> Void) -> Void
        let login: (Kept) -> Login?
        let touch: (Kept) -> Void
    }
}

@MainActor
protocol PasskeySuggestions {
    func offered(in web: WKWebView?) -> [Passkeys.Offered]
    func sign(in web: WKWebView, with id: Data)
}

extension Passkeys: PasskeySuggestions {}

extension Browser {
    /// Use the same coordinator as the page's WebAuthn relay and the same
    /// Apple connection as the one resumed at launch.
    convenience init(record: WindowRecord?, websitePopup: Bool = false, privateWindow: Bool = false) {
        let services = SignInServices(
            passwords: .init(accounts: Vault.kept(matching:wide:), ask: Vault.FillProof.ask,
                             login: Vault.login, touch: Vault.touch),
            apple: Store.testing ? StandInLink.connection() : .shared, passkeys: Passkeys.shared
        )
        self.init(record: record, websitePopup: websitePopup, privateWindow: privateWindow, signIn: services)
    }
}
