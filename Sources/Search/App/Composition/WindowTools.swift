import Combine

@MainActor
protocol ContactOffering {
    func ask() async -> Bool
    @discardableResult func reload() async -> Bool
    func offers(for kind: String) -> [MeCard.Offer]
}

/// One card for all windows of this application. Never create a contacts
/// store when filling is off, unless the user asks to turn it on.
@MainActor
final class SystemContacts: ContactOffering {
    private var card: MeCard?
    private var preference: AnyCancellable?

    init(preferences: Preferences) {
        preference = preferences.$fillsContacts.removeDuplicates().sink { [weak self] on in
            guard let self else { return }
            guard on else { card = nil; return }
            let current = currentCard()
            Task { [weak current] in await current?.prepare() }
        }
    }

    private func currentCard() -> MeCard {
        if let card { return card }
        let made = MeCard()
        card = made
        return made
    }

    func ask() async -> Bool { await currentCard().ask() }
    func reload() async -> Bool { await currentCard().reload() }
    func offers(for kind: String) -> [MeCard.Offer] { card?.offers(for: kind) ?? [] }
}

@MainActor
struct WindowTools {
    let curtain: Curtain
    let floater: Float
    var fetches: Fetches
    let assistance: PageAssistance
    let screenshots: Screenshots
    let captures: PageCaptures
    let menuProbe: MenuProbe?
    let shortcuts: ShortcutStore
    var launcherKey: any LauncherShortcut
    var defaults: any DefaultApplications
    var routes: any ApplicationRoutes
    let sharing: any LinkSharing
    var contacts: any ContactOffering
    let news: any OptIn.Site
    var meetings: MeetingClock
}
