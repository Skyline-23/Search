import Foundation

@MainActor
enum Shared {
    static let windows = LiveApplication(settings: Store.settings, folder: Store.folder).makeWindows()
    static var directory: ProfileDirectory { windows.directory }
    static var prefs: Preferences { windows.preferences }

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
    static let fetches = Fetches(lists: DownloadDirectory(folder: Store.folder), picker: DownloadPicker())
}
