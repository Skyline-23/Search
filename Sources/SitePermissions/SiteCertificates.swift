import AppKit
import Security

/// The server certificate shown on the site card. Displaying a certificate
/// never grants a trust exception or supplies a client identity.
@MainActor
package protocol SiteCertificates {
    func isTrusted(_ trust: SecTrust) async -> Bool
    func show(_ trust: SecTrust, in window: NSWindow)
}
