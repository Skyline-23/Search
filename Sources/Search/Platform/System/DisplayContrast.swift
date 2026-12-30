import AppKit
import Combine

extension WorkspaceApplications {
    var motionSystem: Motion.System {
        .init(reduceMotion: { workspace.accessibilityDisplayShouldReduceMotion },
              conservePower: {
                  let system = ProcessInfo.processInfo
                  return system.isLowPowerModeEnabled || system.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
              })
    }

    /// The first live tab samples the current setting. Building the app
    /// must not install a listener or snapshot a stale launch-time value.
    func contrastChanges() -> AnyPublisher<Bool, Never> {
        Deferred {
            workspace.notificationCenter
                .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
                .map { _ in workspace.accessibilityDisplayShouldIncreaseContrast }
                .prepend(workspace.accessibilityDisplayShouldIncreaseContrast)
        }
        .eraseToAnyPublisher()
    }
}
