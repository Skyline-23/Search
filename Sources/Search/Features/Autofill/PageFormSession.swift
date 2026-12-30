import AutofillRules
import EventDelivery
import WebKit

protocol FormSite {
    static func domain(_ host: String) -> String
}

extension PublicSuffix: FormSite {}

/// The page's own sign-in steps. Only the identifier crosses a delayed
/// check. A newer submission or closing the view cancels outstanding checks.
@MainActor
final class PageFormSession {
    struct Offer {
        let login: Login
        let appleOrigin: String?
        let updateOnly: Bool
        let asksName: Bool
    }

    private struct Submission {
        let id = UUID()
        let date: Date
        let offer: Offer
    }

    let checks = OneShotSubscriptions()
    private var previous: PreviousName?
    private var pending: Submission?
    private let sites: any FormSite.Type

    init(sites: any FormSite.Type) { self.sites = sites }

    func remember(_ user: String, on page: URL?, at now: Date = Date()) {
        if let step = PreviousName(user, on: page, at: now, siteOf: sites.domain) { previous = step }
    }

    func name(on page: URL?, at now: Date = Date()) -> String? {
        previous?.value(on: page, at: now, siteOf: sites.domain)
    }

    func submit(on page: URL?, user: String, password: String, updateOnly: Bool,
                newPassword: Bool, at now: Date = Date()) {
        // Keep the origin at submission. The browser may already have
        // redirected to a different site when the callback arrives.
        guard let identity = SubmissionIdentity(page: page, user: user, previous: previous,
                                                updateOnly: updateOnly, newPassword: newPassword,
                                                at: now, siteOf: sites.domain) else { return }
        let login = Login(host: identity.host, user: identity.name, password: password, used: nil,
                          clear: identity.cleartext)
        let offer = Offer(login: login, appleOrigin: identity.appleOrigin,
                          updateOnly: updateOnly, asksName: identity.asksName)
        checks.cancelAll()
        pending = Submission(date: now, offer: offer)
    }

    func current(at now: Date = Date()) -> UUID? {
        guard let pending else { return nil }
        guard now.timeIntervalSince(pending.date) < 45 else {
            discard()
            return nil
        }
        return pending.id
    }

    /// A visible password box can still be the next step of a login.
    /// Only a confirmed absence permits a save through Apple Passwords.
    func result(for id: UUID, hasPassword: Bool?, at now: Date = Date()) -> Offer? {
        guard current(at: now) == id, hasPassword != true, let offer = pending?.offer else { return nil }
        discard()
        previous = nil
        if hasPassword == false { return offer }
        return Offer(login: offer.login, appleOrigin: nil, updateOnly: offer.updateOnly, asksName: offer.asksName)
    }

    func discard() {
        pending = nil
        checks.cancelAll()
    }
}
