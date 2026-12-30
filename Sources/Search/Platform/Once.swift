import os

/// For a reply and its timeout, or several terminal states of a listener.
/// Claim the result under the lock, then deliver it without holding a lock.
final class Once: Sendable {
    private let completed = OSAllocatedUnfairLock(initialState: false)

    func first() -> Bool {
        completed.withLock { done in
            guard !done else { return false }
            done = true
            return true
        }
    }

    func run(_ work: () -> Void) {
        if first() { work() }
    }
}
