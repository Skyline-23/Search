@MainActor
protocol ContactOffering {
    @discardableResult func reload() async -> Bool
    func offers(for kind: String) -> [MeCard.Offer]
}

extension MeCard: ContactOffering {}

/// Resolve panels and Contacts only when requested. Opening an empty
/// window does not need a connection to the address book.
@MainActor
struct WindowTools {
    let curtain: Curtain
    let floater: Float
    var fetches: Fetches
    let panels: () -> SidePanelPages
    let shortcuts: () -> ShortcutStore
    let contacts: () -> any ContactOffering
}
