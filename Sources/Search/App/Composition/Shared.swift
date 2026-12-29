/// What every window shares: the settings, History, bookmarks, the
/// downloads under way, hidden elements, and the one floating video. The
/// downloads list is each profile's. Each Browser holds its own tabs and
/// what is drawn over them.
@MainActor
enum Shared {
    /// The app delegate and SwiftUI scene share this instance. Accessing it
    /// must not construct a scene or initialize every service at test startup.
    static let windows: Browsers = {
        let sessions = DiskSessionRows()
        let pins = PinLibrary(files: .disk(sessions: sessions, directory: directory), changes: .default)
        return Browsers(pins: pins, records: .disk, sessions: sessions, input: .application, application: LiveApplication())
    }()
    static let directory = ProfileDirectory.production()
    static let prefs = Preferences(store: Store.settings, environment: .live)
    // Preferences installs cookie policies during its own initialization.
    // This path must be usable before that model has finished loading.
    static let sessions = WebsiteSessions(settings: Store.settings, directory: directory, folder: Store.folder,
                                           policy: LiveCookiePolicy(), observeInput: true)

    // Immutable for this launch. Proxy ownership must match the WebKit
    // controllers without constructing a window just to read the policy.
    static let separateExtensions: Bool = {
        if #available(macOS 15.4, *) { return prefs.profileExtensions }
        return false
    }()
    static let curtain = Curtain()
    static let floater = Float()
    static let fetches = Fetches(lists: DownloadDirectory(folder: Store.folder), picker: DownloadPicker())
}
