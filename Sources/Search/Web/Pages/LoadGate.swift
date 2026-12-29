import Combine
import Foundation
import WebKit

/// A one-shot, replayable signal. The store, extension loader or shield
/// owns the work. Each page owns just its subscription to the result.
@MainActor
final class LoadGate {
    private let opened = CurrentValueSubject<Bool, Never>(false)

    static var ready: AnyPublisher<Void, Never> { Just(()).eraseToAnyPublisher() }

    var signal: AnyPublisher<Void, Never> {
        opened.first(where: { $0 }).map { _ in () }.eraseToAnyPublisher()
    }

    func open() {
        if !opened.value { opened.send(true) }
    }
}

extension Publisher where Output == Void, Failure == Never {
    /// The timeout releases only this waiter. A slow restore continues,
    /// and cancelling a tab tears down both branches of its wait.
    func firstSignal(within limit: TimeInterval) -> AnyPublisher<Void, Never> {
        merge(with: Just(()).delay(for: .seconds(limit), scheduler: DispatchQueue.main))
            .first().eraseToAnyPublisher()
    }
}

@MainActor
protocol PageLoadPrerequisite {
    func beforeLoad(in store: WKWebsiteDataStore) -> AnyPublisher<Void, Never>
}
