/// A passkey request can start before a tab has its first window. Its
/// initial coordinator and the one the window lends it must agree. Apple
/// connections can still be supplied per window by the automation harness.
@MainActor
struct SignInProviders {
    var passwords: any PasswordAccess
    var library: any PasswordLibrary
    let importer: PasswordImport
    enum AppleConnection {
        case shared(ApplePasswords)
        case scripted

        @MainActor func forWindow() -> ApplePasswords {
            switch self {
            case .shared(let connection): return connection
            case .scripted: return StandInLink.connection()
            }
        }
    }

    var apple: AppleConnection
    var passkeys: any PasskeyHandling

    func window() -> SignInServices {
        SignInServices(passwords: passwords, library: library, importer: importer,
                       apple: apple.forWindow(), passkeys: passkeys)
    }
}
