import Combine

extension Future where Output: Sendable, Failure == Never {
    /// The subscription and its cancellation stay with the presenting
    /// actor. Only the single, typed reply goes through the continuation.
    @MainActor package var presentedValue: Output {
        get async {
            var token: AnyCancellable?
            defer { token?.cancel() }
            return await withCheckedContinuation { reply in
                token = sink { value in reply.resume(returning: value) }
            }
        }
    }
}
