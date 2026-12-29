import Foundation
import Network
import os

/// Each proxy keeps its own session cache. A favicon request can read it
/// off the main actor without scheduling a UI job. Creating and retiring a
/// URLSession never happens under the lock.
final class ProxySessions: Sendable {
    private struct State: Sendable {
        var current: ProxyConfiguration?
        var generation = 0
        var entries: [String: (generation: Int, session: URLSession)] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func keep(_ proxy: ProxyConfiguration?) {
        state.withLock {
            $0.current = proxy
            // A password-only change also needs fresh credentials, even
            // when the new proxy describes itself exactly as before.
            $0.generation += 1
        }
    }

    func stamp(_ configuration: URLSessionConfiguration) {
        let proxy = state.withLock { $0.current }
        configuration.proxyConfigurations = [proxy].compactMap { $0 }
    }

    func kept(_ purpose: String, make: () -> URLSession) -> URLSession {
        while true {
            let (generation, cached) = state.withLock { ($0.generation, $0.entries[purpose]) }
            if let cached, cached.generation == generation { return cached.session }

            // The factory can call stamp(), change settings or race a
            // second request for the same session. Publish only the first
            // session built for the still-current settings.
            let candidate = make()
            let (chosen, unused) = state.withLock { state -> (URLSession?, URLSession?) in
                guard state.generation == generation else { return (nil, candidate) }
                if let other = state.entries[purpose], other.generation == generation {
                    return (other.session, candidate)
                }
                let prior = state.entries.updateValue((generation, candidate), forKey: purpose)
                return (candidate, prior?.session)
            }
            if let unused, unused !== chosen { unused.finishTasksAndInvalidate() }
            if let chosen { return chosen }
        }
    }

    var session: URLSession {
        kept("shared") {
            let configuration = URLSessionConfiguration.default
            stamp(configuration)
            return URLSession(configuration: configuration)
        }
    }
}
