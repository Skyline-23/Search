import AppKit
import Combine
import ExtensionEvents

@MainActor
struct SystemIdleSource: IdleSource {
    var reading: IdleWatch.Reading {
        IdleWatch.Reading(locked: Self.screenLocked, quiet: Self.quietSeconds)
    }

    var signals: AnyPublisher<Void, Never> {
        let center = DistributedNotificationCenter.default()
        return center.publisher(for: Notification.Name("com.apple.screenIsLocked"))
            .merge(with: center.publisher(for: Notification.Name("com.apple.screenIsUnlocked")))
            .receive(on: DispatchQueue.main)
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    func tick(after delay: TimeInterval) -> AnyPublisher<Void, Never> {
        // Nothing here is urgent. Let the system group this with other wakes.
        Timer.publish(every: delay, tolerance: min(delay / 4, 5), on: .main, in: .default)
            .autoconnect().map { _ in () }.eraseToAnyPublisher()
    }

    static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// Seconds since the last key, click or movement.
    static var quietSeconds: TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }
}
