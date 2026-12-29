import Foundation

@MainActor
enum Shared {
    static let windows = LiveApplication(settings: Store.settings, folder: Store.folder).makeWindows()
    static var directory: ProfileDirectory { windows.directory }
    static var prefs: Preferences { windows.preferences }
}
