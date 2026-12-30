import Combine
import Foundation

/// A worker in a loop can post hundreds of thousands of notifications.
/// Reading the full error list each time once occupied the main thread and
/// gigabytes of memory. Start one delay at the first notification and drop
/// further ones until it fires. Resetting the delay would starve recovery.
package enum ExtensionErrorChecks {
    package static func checks<Delay: Publisher>(
        for context: AnyObject, named name: Notification.Name,
        in center: NotificationCenter, after delay: Delay
    ) -> AnyPublisher<Void, Never> where Delay.Output == Void, Delay.Failure == Never {
        center.publisher(for: name, object: context)
            .flatMap(maxPublishers: .max(1)) { _ in delay.first() }
            .eraseToAnyPublisher()
    }
}
