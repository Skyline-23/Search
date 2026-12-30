import Combine
import Foundation

/// A worker can publish synchronously without sharing a mutable Combine
/// subject between executors. Each channel owns its own notification center.
/// Subscribers stay on the caller's queue until they request another one.
/// The owner serializes sends and never calls a subscriber under its lock.
package struct WorkerEvents<Value: Sendable>: Sendable {
    private let center = NotificationCenter()
    private let update = Notification.Name("update")

    package init() {}

    package var publisher: AnyPublisher<Value, Never> {
        center.publisher(for: update)
            .prefix(while: { $0.object != nil })
            .compactMap { $0.object as? Value }
            .eraseToAnyPublisher()
    }

    package func send(_ value: Value) { center.post(name: update, object: value) }
    package func finish() { center.post(name: update, object: nil) }
}
