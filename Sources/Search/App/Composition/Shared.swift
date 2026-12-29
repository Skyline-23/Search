/// What every window shares: the settings, History, bookmarks, the
/// downloads under way, hidden elements, and the one floating video. The
/// downloads list is each profile's. Each Browser holds its own tabs and
/// what is drawn over them.
@MainActor
enum Shared {
    /// The app delegate and SwiftUI scene share this instance. Accessing it
    /// must not construct a scene or initialize every service at test startup.
    static let windows: Browsers = Browsers(
        pins: PinLibrary(files: .disk(sessions: .disk), changes: .default),
        records: .disk, sessions: .disk, input: .application, application: LiveApplication()
    )
    static let directory = ProfileDirectory.production(windows: { Shared.windows })
    static let prefs = Preferences()
    static let curtain = Curtain()
    static let floater = Float()
    static let fetches = Fetches(lists: DownloadDirectory(file: { id in
        Store.file(id == Profile.personalID ? "downloads.json" : "downloads-\(id.uuidString).json")
    }))
}
