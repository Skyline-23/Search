/// A passkey request can start before a tab has its first window. Its
/// initial coordinator and the one the window lends it must agree. Apple
/// connections can still be supplied per window by the automation harness.
@MainActor
struct SignInProviders {
    var passwords: any PasswordAccess
    let library: any PasswordLibrary
    let importer: PasswordImport
    var apple: () -> ApplePasswords
    var passkeys: any PasskeyHandling

    func window() -> SignInServices {
        SignInServices(passwords: passwords, library: library, importer: importer,
                       apple: apple(), passkeys: passkeys)
    }
}
