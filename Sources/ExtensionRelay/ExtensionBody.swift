import Combine
import EventDelivery
import Foundation

/// One extension fetch, with one serial URLSession delegate queue. Encode
/// chunks on that queue. The end marker travels with the chunks so a tiny
/// response cannot close its port ahead of a pending delivery.
package struct ExtensionBody: Sendable {
    package enum Part: Sendable, Equatable {
        case chunk(String)
        case finished
        case failed
    }

    private let events = WorkerEvents<Part>()

    package init() {}

    package var parts: AnyPublisher<Part, Never> {
        events.publisher.receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    package func receive(_ bytes: Data) {
        events.send(.chunk(bytes.base64EncodedString()))
    }

    package func finish(success: Bool) {
        events.send(success ? .finished : .failed)
        events.finish()
    }
}
