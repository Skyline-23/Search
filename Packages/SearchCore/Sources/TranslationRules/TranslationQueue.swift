import Foundation

/// One consumer per language pair. The system session stays inside the
/// framework's task. Only requests and their translated text cross actors.
public actor TranslationQueue: TextTranslating {
    public struct Batch: Sendable {
        fileprivate let id: UUID
        public let strings: [String]
    }

    private let (stream, input) = AsyncStream<Batch>.makeStream()
    private var taken = false
    private var closed = false
    private var pending: [UUID: CheckedContinuation<[String], Error>] = [:]

    public init() {}

    /// A second appearance of a host must not start another iterator.
    public func takeBatches() -> AsyncStream<Batch>? {
        guard !taken, !closed else { return nil }
        taken = true
        return stream
    }

    public func translate(_ strings: [String]) async throws -> [String] {
        let batch = Batch(id: UUID(), strings: strings)
        return try await withTaskCancellationHandler {
            guard !closed, !Task.isCancelled else { throw CancellationError() }
            return try await withCheckedThrowingContinuation { answer in
                pending[batch.id] = answer
                if case .terminated = input.yield(batch) { close() }
            }
        } onCancel: {
            Task { await self.complete(batch, with: .failure(CancellationError())) }
        }
    }

    /// Cancellation can race buffering, before the system is ready.
    public func isPending(_ batch: Batch) -> Bool { pending[batch.id] != nil }

    public func complete(_ batch: Batch, with result: Result<[String], Error>) {
        pending.removeValue(forKey: batch.id)?.resume(with: result)
    }

    public func close() {
        closed = true
        input.finish()
        let replies = pending.values
        pending.removeAll()
        for reply in replies { reply.resume(throwing: CancellationError()) }
    }
}
