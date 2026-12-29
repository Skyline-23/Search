import WebKit

/// The three sources under a sign-in field. The window owns its list and
/// pending picks. The connections can outlive it, so closing one window
/// must not disconnect another or forget its passkey request.
struct SignInServices {
    let passwords: Passwords
    let library: any PasswordLibrary
    var importer = PasswordImport()
    let apple: ApplePasswords
    let passkeys: any PasskeyHandling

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
protocol PasskeyHandling: AnyObject {
    func perform(_ body: [String: Any], from caller: Passkeys.Caller, delegated: Bool,
                 answer: @escaping ([String: Any]) -> Void)
    func cancel(token: String?)
    func forget(_ web: WKWebView)
    func offered(in web: WKWebView?) -> [Passkeys.Offered]
    func sign(in web: WKWebView, with id: Data)
}

extension Passkeys: PasskeyHandling {}
