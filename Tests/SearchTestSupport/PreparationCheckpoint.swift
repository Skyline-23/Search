import Combine

/// A fixture can change its inputs exactly once between a worker preparing a
/// candidate and the application accepting it. No clock or polling is involved.
@MainActor
final class PreparationCheckpoint {
    private let prepared = PassthroughSubject<Void, Never>()
    var first: AnyPublisher<Void, Never> { prepared.prefix(1).eraseToAnyPublisher() }
    func reach() { prepared.send() }
}
