import Combine
import Foundation

/// One in-flight request owns its delivery, deadline and page subscriptions.
/// An answer may arrive synchronously. Always subscribe before starting work.
/// Stopping a session drops the whole request, even if WebKit never replies.
@MainActor
final class AutomationReply {
    typealias Message = [String: Any]

    private let output = PassthroughSubject<Message, Never>()
    var messages: AnyPublisher<Message, Never> { output.eraseToAnyPublisher() }
    private(set) var pending = true
    private var work = Set<AnyCancellable>()

    func keep(_ subscription: AnyCancellable) {
        guard pending else { return subscription.cancel() }
        work.insert(subscription)
    }

    func expire(after seconds: TimeInterval, with message: Message) {
        keep(Just(message).delay(for: .seconds(seconds), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.send($0) })
    }

    func send(_ message: Message) {
        guard pending else { return }
        pending = false
        output.send(message)
        finish()
    }

    func cancel() {
        guard pending else { return }
        pending = false
        finish()
    }

    private func finish() {
        output.send(completion: .finished)
        work.removeAll()
    }
}
