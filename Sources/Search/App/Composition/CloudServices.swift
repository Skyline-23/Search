import Combine
import Foundation

private struct CloudKitEngines: ICloudEngineFactory {
    func makeEngine(for owner: ICloudSync, state: Data?) -> any ICloudEngine {
        CloudKitEngine(owner: owner, state: state)
    }
}

extension ICloudActivity {
    static func application(_ prefs: Preferences) -> Self {
        Self(notifications: .default, preferences: prefs.objectWillChange.eraseToAnyPublisher(),
             ticks: Timer.publish(every: 30, tolerance: 5, on: .main, in: .default)
                .autoconnect().map { _ in () }.eraseToAnyPublisher())
    }
}

extension ICloudSync {
    static let shared = ICloudSync(
        local: MacSide(windows: Shared.windows), defaults: Store.settings, file: Store.file("icloud.json"),
        available: !Store.testing && ICloudSync.entitled, mac: ThisMac.fingerprint,
        activity: .application(Shared.prefs), engines: CloudKitEngines()
    )
}
