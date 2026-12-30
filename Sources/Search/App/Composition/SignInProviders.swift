import AppKit
import Combine

enum AppleConnectionEvent {
    case sleep, wake, quit

    @MainActor
    static func events(for desktop: any DesktopActivity) -> AnyPublisher<Self, Never> {
        Publishers.Merge3(
            desktop.appEvents.publisher(for: NSApplication.willTerminateNotification).map { _ in Self.quit },
            desktop.workspaceEvents.publisher(for: NSWorkspace.willSleepNotification).map { _ in Self.sleep },
            desktop.workspaceEvents.publisher(for: NSWorkspace.didWakeNotification).map { _ in Self.wake }
        ).eraseToAnyPublisher()
    }
}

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
