@MainActor
protocol ContactOffering {
    @discardableResult func reload() async -> Bool
    func offers(for kind: String) -> [MeCard.Offer]
}

/// Only a field requesting contact details should open the system address book.
struct SystemContacts: ContactOffering {
    func reload() async -> Bool { await MeCard.shared.reload() }
    func offers(for kind: String) -> [MeCard.Offer] { MeCard.shared.offers(for: kind) }
}

/// Resolve Contacts only when requested. Opening an empty
/// window does not need a connection to the address book.
@MainActor
struct WindowTools {
    let curtain: Curtain
    let floater: Float
    var fetches: Fetches
    let shortcuts: ShortcutStore
    let contacts: any ContactOffering
    let news: any OptIn.Site
    var meetings: MeetingClock
}
