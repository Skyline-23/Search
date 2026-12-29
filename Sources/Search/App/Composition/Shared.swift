import Foundation

@MainActor
enum Shared {
    static let windows = LiveApplication(settings: Store.settings, folder: Store.folder).makeWindows()
    static var directory: ProfileDirectory { windows.directory }
    static var prefs: Preferences { windows.preferences }

    // Immutable for this launch. Proxy ownership must match the WebKit
    // controllers without constructing a window just to read the policy.
    static let separateExtensions: Bool = {
        if #available(macOS 15.4, *) { return prefs.profileExtensions }
        return false
    }()
}
