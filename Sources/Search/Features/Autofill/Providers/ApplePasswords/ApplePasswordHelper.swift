import Foundation
import NativeMessaging

/// An application supplies one helper source. Inspecting availability can
/// never start a connection or ask the user to pair.
@MainActor
protocol ApplePasswordHelper {
    var canOffer: Bool { get }
    func makeLink(kept: Bool) throws -> AppleLink
    func silence() -> String
}

@MainActor
final class InstalledPasswordHelper: ApplePasswordHelper {
    private let hosts: NativeHosts
    private let socket: URL

    init(hosts: NativeHosts, socket: URL) {
        self.hosts = hosts
        self.socket = socket
    }

    /// Signature lookup is only needed on the first eligible form.
    private(set) lazy var canOffer: Bool = {
        guard #available(macOS 15.4, *) else { return false }
        return AppleHelper.program() != nil
    }()

    func makeLink(kept: Bool) throws -> AppleLink {
        guard #available(macOS 15.4, *) else {
            throw ApplePasswords.Unavailable(errorDescription: "Needs macOS 15.4 or later")
        }
        // Revalidate the current program before launch. A cached decision
        // to show a suggestion is never authority to start a program.
        guard let program = AppleHelper.program() else {
            throw ApplePasswords.Unavailable(errorDescription: "Apple's Passwords helper isn't on this Mac")
        }
        return ApplePasswords.link(to: program, kept: kept, hosts: hosts, socket: socket)
    }

    func silence() -> String {
        guard #available(macOS 15.4, *) else { return "no keeper runs" }
        return UnixSocket.silence(socket)
    }
}

/// Recover an existing connection without granting permission to create
/// a new helper. Availability checks and user-initiated launches stay separate.
@MainActor
protocol PairingRecovery {
    func recoverLink() async -> KeptLink?
}

struct KeeperRecovery: PairingRecovery {
    let socket: URL

    func recoverLink() async -> KeptLink? {
        guard #available(macOS 15.4, *) else { return nil }
        let link = KeeperLink(socket: socket, launch: nil)
        return (try? await link.start()) == nil ? nil : link
    }
}
