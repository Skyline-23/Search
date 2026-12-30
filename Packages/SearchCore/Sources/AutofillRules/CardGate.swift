import Foundation

/// Payment eligibility is evaluated at offer time and again before filling.
/// Normal sessions require HTTPS. A test session may supply its own loopback
/// checkout and additional frame origins without changing another session.
public struct CardGate: Sendable {
    private let testOrigins: Set<String>?

    public init() { testOrigins = nil }

    public init(testOrigins: Set<String>) {
        self.testOrigins = testOrigins
    }

    /// The hosts payment services serve their card frames from, inside a
    /// shop's page: exact hosts, "*." for any subdomain of one, and "*"
    /// inside a label for a part of it (Adyen's regional hosts). Never a
    /// whole domain that also serves pages of anyone's: a frame of any other
    /// host is never offered a card, whatever its boxes say.
    private static let paymentSites: [String] = [
        "js.stripe.com",                        // Stripe Elements
        "*.braintreegateway.com",               // Braintree hosted fields
        "checkoutshopper-*.adyen.com",          // Adyen Web components
        "js.checkout.com",                      // Checkout.com Frames
        "www.paypal.com", "www.sandbox.paypal.com", // PayPal card fields
        "web.squarecdn.com", "sandbox.web.squarecdn.com", // Square Web Payments
        "js.mollie.com",                        // Mollie Components
        "api.recurly.com",                      // Recurly hosted fields
        "checkout.pci.shopifyinc.com",          // Shopify checkout's card frame
        "core.spreedly.com",                    // Spreedly iFrame
    ]

    private static func loopback(_ host: String?) -> Bool {
        guard let host = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".localhost")
    }

    /// Over https. A test run (the hidden probe, the unit tests) also takes
    /// a loopback address over plain http; a release never does.
    public func secure(scheme: String?, host: String?) -> Bool {
        let scheme = scheme?.lowercased()
        return scheme == "https" || (testOrigins != nil && scheme == "http" && Self.loopback(host))
    }

    private static func payment(_ host: String) -> Bool {
        let host = host.lowercased()
        return paymentSites.contains { site in
            if site.hasPrefix("*.") {
                let rest = String(site.dropFirst(2))
                return host.hasSuffix("." + rest) && host.count > rest.count + 1
            }
            if site.contains("*") {
                let pattern = "^" + site.split(separator: "*", omittingEmptySubsequences: false)
                    .map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[a-z0-9-]+") + "$"
                return host.range(of: pattern, options: .regularExpression) != nil
            }
            return host == site
        }
    }

    /// "https://js.stripe.com", the port only when it isn't the scheme's own.
    public static func origin(scheme: String, host: String, port: Int) -> String {
        let scheme = scheme.lowercased()
        let usual = port == 0 || (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
        let bracketed = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(bracketed.lowercased())" + (usual ? "" : ":\(port)")
    }

    public struct Frame: Equatable, Sendable {
        let scheme: String
        let host: String
        let port: Int

        public init(scheme: String, host: String, port: Int) {
            self.scheme = scheme
            self.host = host
            self.port = port
        }

        public var origin: String { CardGate.origin(scheme: scheme, host: host, port: port) }
    }

    /// Whether a box on `page` (in `frame`, nil for the page itself or a
    /// frame of its own origin) may be offered saved cards.
    /// `site`: the registrable domain behind a host.
    public func offers(page: URL?, privateTab: Bool, agent: Bool, frame: Frame?,
                       site: (String) -> String) -> Bool {
        guard !privateTab, !agent, let page, let pageHost = page.host()?.lowercased(), !pageHost.isEmpty,
              secure(scheme: page.scheme, host: pageHost)
        else { return false }
        guard let frame else { return true }
        guard secure(scheme: frame.scheme, host: frame.host), !frame.host.isEmpty else { return false }
        // A frame over plain http in an https page: never.
        if page.scheme?.lowercased() == "https", frame.scheme.lowercased() != "https" { return false }
        if FramePolicy.sameOrigin(scheme: frame.scheme, host: frame.host, port: frame.port, as: page) { return true }
        if frame.scheme.lowercased() == page.scheme?.lowercased(), site(frame.host.lowercased()) == site(pageHost) { return true }
        return Self.payment(frame.host) || testOrigins?.contains(frame.origin) == true
    }
}
