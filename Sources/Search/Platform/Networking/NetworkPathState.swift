import Combine
import Foundation
import Network

struct NetworkPathState: Equatable, Sendable {
    let connected: Bool
    let interfaces: [String]

    /// Subscribe on demand. A cancelled launch releases its monitor even
    /// when the network stays unchanged for the rest of the process.
    /// The monitor is lazy and lasts exactly as long as one subscription.
    /// A path and its interface objects never leave the network callback.
    @MainActor static func system() -> AnyPublisher<Self, Never> {
        Deferred { Feed().start() }.eraseToAnyPublisher()
    }

    @MainActor
    private final class Feed {
        private let monitor = NWPathMonitor()
        private let paths = CurrentValueSubject<NetworkPathState?, Never>(nil)

        func start() -> AnyPublisher<NetworkPathState, Never> {
            monitor.pathUpdateHandler = { [weak self] path in
                let snapshot = NetworkPathState(connected: path.status == .satisfied,
                                                interfaces: path.availableInterfaces.map(\.name))
                DispatchQueue.main.async { [weak self] in self?.paths.send(snapshot) }
            }
            monitor.start(queue: .global(qos: .utility))
            return paths.compactMap { $0 }
                .handleEvents(receiveCancel: { self.monitor.cancel() })
                .eraseToAnyPublisher()
        }
    }
}
