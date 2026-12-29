import Foundation

/// A script can supply a different helper to every window. Launch still
/// resumes the one kept pairing for this installation, when requested.
@MainActor
protocol AppleConnections {
    var keeperSocket: URL? { get }
    var keeper: ApplePasswords { get }
    func forWindow() -> ApplePasswords
}

extension ApplePasswords: AppleConnections {
    var keeperSocket: URL? { nil }
    var keeper: ApplePasswords { self }
    func forWindow() -> ApplePasswords { self }
}

/// A passkey request can start before a tab has its first window. Its
/// initial coordinator and the one the window lends it must agree. Apple
/// connections can still be supplied per window by the automation harness.
@MainActor
struct SignInProviders {
    let protection: PasswordProtection
    let cards: CardKeeper
    var passwords: any PasswordAccess
    var library: any PasswordLibrary
    let importer: PasswordImport
    var apple: any AppleConnections
    var passkeys: any PasskeyHandling

    func window() -> SignInServices {
        SignInServices(cards: cards, passwords: passwords, library: library, importer: importer,
                       apple: apple.forWindow(), passkeys: passkeys)
    }
}
