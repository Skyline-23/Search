import Combine

/// A WebKit question must get exactly one reply, even if its presenter
/// goes away. Install the subscription before the question can be presented.
/// No value is replayed or retained, including text entered in a prompt.
@MainActor
package final class PageReply<Value> {
    private let dismissed: Value
    private let channel = PassthroughSubject<Value, Never>()
    private let delivery: AnyCancellable
    private var pending = true

    package init(dismissed: Value, connect: (AnyPublisher<Value, Never>) -> AnyCancellable) {
        self.dismissed = dismissed
        delivery = connect(channel.eraseToAnyPublisher())
    }

    package func answer(_ value: Value) {
        guard pending else { return }
        pending = false
        channel.send(value)
        channel.send(completion: .finished)
    }

    isolated deinit {
        if pending {
            channel.send(dismissed)
            channel.send(completion: .finished)
        }
    }
}
