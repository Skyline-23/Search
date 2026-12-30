import AutofillRules
import Foundation

extension Browser {
    struct CardOffer: Equatable {
        let secret: CardSecret
        /// The site it was sent from (registrable domain).
        let site: String
        let at: Date
        var title: String { secret.brand.name + " " + CardNumber.masked(secret.last4) }
    }

    /// The card offer's Save.
    func keepCardOffer() {
        guard let offer = cardOffering else { return }
        cardOffering = nil
        guard signIn.cards.macHasPassword else { announce(CardKeeper.needsPassword); return }
        guard signIn.cards.shelf.keep(offer.secret, nickname: "", replacing: nil) != nil else {
            announce(signIn.cards.macHasPassword ? "The keychain refused it" : CardKeeper.needsPassword)
            return
        }
        cardsChanged &+= 1
        announce("\(offer.title) saved in Search")
    }

    func dropCardOffer() { cardOffering = nil }

    /// Never offered again for this site.
    func neverCardOffer() {
        guard let offer = cardOffering else { return }
        signIn.cards.never.insert(offer.site)
        cardOffering = nil
        announce("Never for \(offer.site)")
    }

    /// A page sent a form with a card in it: offered a place in the
    /// keychain if it is a real number (Luhn and length), with an expiry,
    /// and not already kept. Never silently, never in a private tab (Tab
    /// says nothing there), never from a site told never.
    func cardSent(from tab: Tab, site host: String, _ fields: [String: String]) {
        guard prefs.fillsCards, prefs.canKeepCards, !tab.shy, !tab.agent,
              tab.address.flatMap(Browser.extensionHost(of:)) == nil,
              pageServices.handlers.cardGate.secure(scheme: tab.pageAddress?.scheme, host: tab.pageAddress?.host()),
              !signIn.cards.isNever(host),
              let number = fields["number"].flatMap(CardNumber.clean), CardNumber.valid(number)
        else { return }
        let expiry = fields["cc-exp"].flatMap(CardExpiry.parse)
            ?? fields["cc-exp-month"].flatMap(Int.init).flatMap { month in
                fields["cc-exp-year"].flatMap(Int.init).flatMap { CardExpiry(month: month, year: $0) }
            }
        guard let expiry, !expiry.expired() else { return }
        let holder = fields["cc-name"]
            ?? [fields["cc-given-name"], fields["cc-family-name"]].compactMap { $0 }.joined(separator: " ")
        let secret = CardSecret(number: number, holder: String(holder.prefix(80)), expiry: expiry)
        guard !signIn.cards.known(secret) else { return }
        let offer = CardOffer(secret: secret, site: Vault.registrable(host), at: Date())
        cardOffering = offer
        // Not left in memory for ever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, self.cardOffering == offer else { return }
            self.cardOffering = nil
        }
    }
}
