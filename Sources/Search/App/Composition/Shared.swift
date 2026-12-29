/// What every window shares: the settings, History, bookmarks, the
/// downloads under way, hidden elements, and the one floating video. The
/// downloads list is each profile's (Loot.of). Each window's Browser holds only its own tabs and
/// what is drawn over them.
@MainActor
enum Shared {
    static let prefs = Preferences()
    static let curtain = Curtain()
    static let floater = Float()
    static let fetches = Fetches()
}
