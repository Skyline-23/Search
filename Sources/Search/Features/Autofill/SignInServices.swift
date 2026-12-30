import Combine
import WebKit

/// The three sources under a sign-in field. The window owns its list and
/// pending picks. The connections can outlive it, so closing one window
/// must not disconnect another or forget its passkey request.
struct SignInServices {
    let cards: CardKeeper
    let passwords: any PasswordAccess
    let library: any PasswordLibrary
    var importer = PasswordImport()
    let apple: ApplePasswords
    let passkeys: any PasskeyHandling
}

/// Account lookup exposes metadata only. A proof never carries a secret:
/// the destination must still be current when the window asks to read it.
@MainActor
protocol PasswordAccess {
    func accounts(_ host: String, _ wide: Bool) -> [Kept]
    func ask(_ host: String, _ shy: Bool) -> AnyPublisher<Bool, Never>
    func login(_ kept: Kept) -> Login?
    func touch(_ kept: Kept)
}

@MainActor
protocol PasskeyHandling: AnyObject {
    var permission: PasskeyPermission { get }
    var securityKeysPossible: Bool { get }
    var offerChanges: AnyPublisher<WKWebView, Never> { get }
    var activity: PasskeyActivity { get }
    func perform(_ body: [String: Any], from caller: Passkeys.Caller) -> AnyPublisher<[String: Any], Never>
    func cancel(token: String?)
    func forget(_ web: WKWebView)
    func offered(in web: WKWebView?) -> [Passkeys.Offered]
    func sign(in web: WKWebView, with id: Data)
}

extension Passkeys: PasskeyHandling {}
