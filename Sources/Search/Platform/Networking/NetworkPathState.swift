import Combine
import Foundation
import Network

struct NetworkPathState: Equatable, Sendable {
    let connected: Bool
    let interfaces: [String]

    /// Subscribe on demand. A cancelled launch releases its monitor even
    /// when the network stays unchanged for the rest of the process.
    static func system() -> AnyPublisher<Self, Never> {
        Deferred {
            let monitor = NWPathMonitor()
            let paths = CurrentValueSubject<Self?, Never>(nil)
            monitor.pathUpdateHandler = { [weak paths] path in
                paths?.send(Self(connected: path.status == .satisfied,
                                 interfaces: path.availableInterfaces.map(\.name)))
            }
            monitor.start(queue: .global(qos: .utility))
            return paths.compactMap { $0 }
                .handleEvents(receiveCancel: { monitor.cancel() })
                .receive(on: DispatchQueue.main)
        }.eraseToAnyPublisher()
    }
}
