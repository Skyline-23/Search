import AppKit
import Combine

@MainActor
enum DisplayContrast {
    /// The first live tab samples the current setting. Building the app
    /// must not install a listener or snapshot a stale launch-time value.
    static func changes() -> AnyPublisher<Bool, Never> {
        Deferred {
            let workspace = NSWorkspace.shared
            return workspace.notificationCenter
                .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
                .map { _ in workspace.accessibilityDisplayShouldIncreaseContrast }
                .prepend(workspace.accessibilityDisplayShouldIncreaseContrast)
        }
        .eraseToAnyPublisher()
    }
}
