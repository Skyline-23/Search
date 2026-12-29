import AppKit
import Combine

/// A local monitor has to return the original event or nil before AppKit
/// dispatches it. Keep the decision on the main actor throughout send().
@MainActor
enum WindowInput {
    final class Event {
        let value: NSEvent
        private(set) var consumed = false

        init(_ value: NSEvent) { self.value = value }

        func consume() { consumed = true }
    }

    case application
    case events(AnyPublisher<Event, Never>)

    /// Subscribers run synchronously. Each gesture listens only for its
    /// own events, and releasing its subscription removes the monitor.
    var menuTracking: AnyPublisher<MenuTracking, Never> {
        switch self {
        case .application:
            let center = NotificationCenter.default
            return Publishers.Merge3(
                center.publisher(for: NSMenu.didBeginTrackingNotification).map { _ in MenuTracking.begin },
                center.publisher(for: NSMenu.didEndTrackingNotification).map { _ in MenuTracking.end },
                deactivations.map { MenuTracking.reset }
            ).eraseToAnyPublisher()
        case .events:
            return Empty().eraseToAnyPublisher()
        }
    }

    enum MenuTracking { case begin, end, reset }

    var deactivations: AnyPublisher<Void, Never> {
        switch self {
        case .application:
            return NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
                .map { _ in () }.eraseToAnyPublisher()
        case .events:
            return Empty().eraseToAnyPublisher()
        }
    }

    func publisher(matching mask: NSEvent.EventTypeMask) -> AnyPublisher<Event, Never> {
        switch self {
        case .application:
            return Deferred {
                let events = PassthroughSubject<Event, Never>()
                let monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak events] event in
                    guard let events else { return event }
                    let input = Event(event)
                    events.send(input)
                    return input.consumed ? nil : event
                }
                return events.handleEvents(receiveCancel: {
                    if let monitor { NSEvent.removeMonitor(monitor) }
                })
            }.eraseToAnyPublisher()
        case .events(let events):
            return events.filter { mask.contains(.init(type: $0.value.type)) }.eraseToAnyPublisher()
        }
    }
}
