import AppKit
import CloudKit
import Combine

@MainActor
protocol ICloudEngineFactory {
    func makeEngine(for owner: ICloudSync, state: Data?) -> any ICloudEngine
}

/// Only an enabled session observes the local application. Subscription
/// owns the timer and notification registrations together.
@MainActor
struct ICloudActivity {
    enum Event { case edit, active, account, tick }
    let events: AnyPublisher<Event, Never>

    init(notifications: NotificationCenter, preferences: AnyPublisher<Void, Never>,
         ticks: AnyPublisher<Void, Never>) {
        let edits = [Spaces.changed, Pins.changed, Bookmarks.saved].map { name in
            notifications.publisher(for: name).map { _ in Event.edit }.eraseToAnyPublisher()
        }
        let active = notifications.publisher(for: NSApplication.didBecomeActiveNotification)
            .map { _ in Event.active }.eraseToAnyPublisher()
        let account = notifications.publisher(for: .CKAccountChanged)
            .receive(on: DispatchQueue.main).map { _ in Event.account }.eraseToAnyPublisher()
        events = Publishers.MergeMany(edits + [
            preferences.map { Event.edit }.eraseToAnyPublisher(), active, account,
            ticks.map { Event.tick }.eraseToAnyPublisher()
        ]).eraseToAnyPublisher()
    }
}
