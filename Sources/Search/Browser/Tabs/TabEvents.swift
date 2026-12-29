import Combine
import Foundation

@MainActor
protocol TabEventRecipient: AnyObject {
    func receive(_ event: TabEvent, from tab: Tab)
}

enum TabEvent {
    case playback(noisy: Bool, stilled: Bool)
    case remember, blankChanged, twins
    case title(String)
}

/// A window subscribes once. Its tabs hold weak references to this route,
/// never to a collection of sinks in the window. Moving a tab changes the
/// recipient in one assignment. There is no replay and no retained tab.
@MainActor
final class TabEvents {
    private let messages = PassthroughSubject<(Tab, TabEvent), Never>()
    private let delivery: AnyCancellable

    init(_ recipient: any TabEventRecipient) {
        delivery = messages.sink { [weak recipient] tab, event in
            recipient?.receive(event, from: tab)
        }
    }

    func send(_ event: TabEvent, from tab: Tab) {
        messages.send((tab, event))
    }
}

extension Tab {
    func report(_ event: TabEvent) { events?.send(event, from: self) }
}
