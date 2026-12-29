import Combine

/// Keep a subscription until the first reply or cancellation. Several
/// page reads or requests for a sheet can overlap in the same window.
@MainActor
final class OneShotSubscriptions {
    private final class Reading {
        var token: AnyCancellable?
    }

    private var readings: [ObjectIdentifier: Reading] = [:]
    var count: Int { readings.count }

    func observe<P: Publisher>(_ request: P, using subscribe: (AnyPublisher<P.Output, Never>) -> AnyCancellable)
        where P.Failure == Never {
        let reading = Reading()
        let id = ObjectIdentifier(reading)
        // Install first. A blank page or a cached answer may finish in sink.
        readings[id] = reading
        let answer = request.first().handleEvents(receiveCompletion: { [weak self] _ in
            self?.readings[id] = nil
        })
        reading.token = subscribe(answer.eraseToAnyPublisher())
    }

    /// Some commands start immediately, even when no caller needs the
    /// result. Awaiters still get a terminal value if the window closes.
    func start<P: Publisher>(_ work: P, cancelled: P.Output) -> Future<P.Output, Never> where P.Failure == Never {
        Future { resolve in
            self.observe(work.replaceEmpty(with: cancelled)) { answer in
                answer.handleEvents(receiveCancel: { resolve(.success(cancelled)) })
                    .sink { resolve(.success($0)) }
            }
        }
    }

    func cancelAll() {
        let pending = readings
        readings.removeAll()
        for reading in pending.values { reading.token?.cancel() }
    }
}
