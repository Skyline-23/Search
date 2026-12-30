import Combine

/// Keep a subscription until the first reply or cancellation. Several
/// page reads or requests for a sheet can overlap in the same window.
@MainActor
package final class OneShotSubscriptions {
    private final class Reading {
        var request: AnyCancellable?
        var delivery: AnyCancellable?

        func cancel() {
            request?.cancel()
            delivery?.cancel()
        }
    }

    private var readings: [ObjectIdentifier: Reading] = [:]
    package init() {}

    package var count: Int { readings.count }

    package func observe<P: Publisher>(_ request: P, using subscribe: (AnyPublisher<P.Output, Never>) -> AnyCancellable)
        where P.Failure == Never {
        let reading = Reading()
        let id = ObjectIdentifier(reading)
        // Install first. A blank page or a cached answer may finish in sink.
        readings[id] = reading
        // handleEvents receives completion before its downstream subscriber.
        // Dropping the last token there would cancel a successful response
        // just before its sink could receive .finished.
        let reply = PassthroughSubject<P.Output, Never>()
        reading.delivery = subscribe(reply.eraseToAnyPublisher())
        reading.request = request.first().sink(receiveCompletion: { [weak self] completion in
            reply.send(completion: completion)
            self?.readings[id] = nil
        }, receiveValue: reply.send)
    }

    /// Some commands start immediately, even when no caller needs the
    /// result. Awaiters still get a terminal value if the window closes.
    package func start<P: Publisher>(_ work: P, cancelled: P.Output) -> Future<P.Output, Never> where P.Failure == Never {
        Future { resolve in
            self.observe(work.replaceEmpty(with: cancelled)) { answer in
                answer.handleEvents(receiveCancel: { resolve(.success(cancelled)) })
                    .sink { resolve(.success($0)) }
            }
        }
    }

    package func cancelAll() {
        let pending = readings
        readings.removeAll()
        for reading in pending.values { reading.cancel() }
    }
}
