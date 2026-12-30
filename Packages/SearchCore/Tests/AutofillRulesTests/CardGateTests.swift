import AutofillRules
import Foundation
import XCTest

final class CardGateTests: XCTestCase {
    // Exercise the same-site decision with a deterministic suffix policy.
    private func domain(_ host: String) -> String {
        host.hasSuffix(".example.com") ? "example.com" : host
    }

    private func offers(_ page: String, privateTab: Bool = false, agent: Bool = false, frame: String? = nil,
                        extra: Set<String> = []) -> Bool {
        let gate = frame.flatMap(URL.init(string:)).map {
            CardGate.Frame(scheme: $0.scheme ?? "", host: $0.host() ?? "", port: $0.port ?? 0)
        }
        return CardGate(testOrigins: extra).offers(page: URL(string: page), privateTab: privateTab, agent: agent,
                                                    frame: gate, site: domain)
    }

    func testWhereCardsAreOffered() {
        XCTAssertTrue(offers("https://shop.example.com/checkout"))
        XCTAssertFalse(offers("https://shop.example.com/checkout", privateTab: true), "never in a private tab")
        XCTAssertFalse(offers("https://shop.example.com/checkout", agent: true), "never in an agent's tab")
        XCTAssertFalse(offers("http://shop.example.com/checkout"), "never over plain http")
        XCTAssertTrue(offers("http://127.0.0.1:8840/checkout"), "a test run's loopback shop")
        XCTAssertFalse(CardGate().secure(scheme: "http", host: "127.0.0.1"), "never in a release")
        XCTAssertFalse(CardGate().secure(scheme: "http", host: "shop.localhost"))
        XCTAssertTrue(CardGate().secure(scheme: "https", host: "shop.example.com"))
        XCTAssertTrue(offers("http://shop.localhost:8840/"))
        XCTAssertFalse(offers("file:///Users/me/checkout.html"))
        XCTAssertFalse(offers("webkit-extension://abc/popup.html"))
    }

    func testWhichFramesMayTakeACard() {
        let shop = "https://shop.example.com/checkout"
        XCTAssertTrue(offers(shop, frame: "https://shop.example.com/pay"), "the page's own origin")
        XCTAssertTrue(offers(shop, frame: "https://pay.example.com/"), "a frame of the same site")
        XCTAssertTrue(offers(shop, frame: "https://js.stripe.com/v3/elements-inner-card.html"), "Stripe's frame")
        XCTAssertTrue(offers(shop, frame: "https://assets.braintreegateway.com/web/hosted-fields"), "Braintree's")
        XCTAssertFalse(offers(shop, frame: "https://ads.example.net/"), "any other site's frame: never")
        XCTAssertFalse(offers(shop, frame: "https://js.stripe.com.evil.test/"), "a look-alike host")
        XCTAssertFalse(offers(shop, frame: "https://notstripe.com/"), "a look-alike name")
        XCTAssertTrue(offers(shop, frame: "https://checkoutshopper-live.adyen.com/checkoutshopper/securedfields/"), "Adyen's")
        XCTAssertTrue(offers(shop, frame: "https://checkoutshopper-live-us.adyen.com/"), "Adyen's regional host")
        for host in ["https://paypal.com/", "https://checkout.com/", "https://chargebee.com/", "https://recurly.com/",
                     "https://braintreegateway.com/", "https://evil.adyen.com/", "https://checkoutshopper-live.adyen.com.evil.test/",
                     "https://stripe.com/", "https://www.paypal.com.evil.test/"] {
            XCTAssertFalse(offers(shop, frame: host), "not a payment frame's own host: \(host)")
        }
        XCTAssertFalse(offers(shop, frame: "http://js.stripe.com/"), "a plain http frame in an https page")
        XCTAssertFalse(offers(shop, privateTab: true, frame: "https://js.stripe.com/"), "a private tab's frame neither")
        XCTAssertFalse(offers("http://127.0.0.1:8840/", frame: "http://localhost:8841/"), "another loopback origin isn't a payment service")
        XCTAssertTrue(offers("http://127.0.0.1:8840/", frame: "http://localhost:8841/", extra: ["http://localhost:8841"]),
                      "unless a test run names it one")
    }

    func testALocalProbeCannotEnableOffersInANormalSession() {
        let local = URL(string: "http://127.0.0.1:8840/")
        let frame = CardGate.Frame(scheme: "https", host: "other.example.org", port: 8443)
        let normal = CardGate()
        let probe = CardGate(testOrigins: [frame.origin])
        let shop = URL(string: "https://shop.example.com")
        XCTAssertTrue(probe.offers(page: local, privateTab: false, agent: false, frame: nil, site: domain))
        XCTAssertFalse(normal.offers(page: local, privateTab: false, agent: false, frame: nil, site: domain))
        XCTAssertTrue(probe.offers(page: shop, privateTab: false, agent: false, frame: frame, site: domain))
        XCTAssertFalse(normal.offers(page: shop, privateTab: false, agent: false, frame: frame, site: domain))
        XCTAssertFalse(probe.offers(page: shop, privateTab: false, agent: true, frame: frame, site: domain))
        XCTAssertFalse(probe.offers(page: shop, privateTab: true, agent: false, frame: frame, site: domain))
    }
}
