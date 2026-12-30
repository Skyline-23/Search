import Combine
import Foundation

/// Signals and timer ticks arrive on the main thread. Reading the current
/// state on demand avoids polling a machine with no listening extensions.
@MainActor
package protocol IdleSource {
    var reading: IdleWatch.Reading { get }
    var signals: AnyPublisher<Void, Never> { get }
    func tick(after delay: TimeInterval) -> AnyPublisher<Void, Never>
}

/// Tells each listening context when the Mac becomes idle, locked or active
/// again, as chrome.idle does, without anyone asking.
@MainActor
package final class IdleWatch {
    package struct Reading: Sendable {
        let locked: Bool
        let quiet: TimeInterval

        package init(locked: Bool, quiet: TimeInterval) {
            self.locked = locked
            self.quiet = quiet
        }
    }

    private let source: any IdleSource
    private var ears: [ExtensionEar] = []
    private var timer: AnyCancellable?
    private var changes: AnyCancellable?

    init(source: any IdleSource) { self.source = source }

    /// Whether anything is scheduled or observed: never, with nobody listening.
    var isRunning: Bool { timer != nil || changes != nil }

    package func state(threshold: TimeInterval) -> String { Self.state(source.reading, threshold: threshold) }

    /// The state chrome.idle reports for a reading: locked beats idle.
    nonisolated static func state(_ reading: Reading, threshold: TimeInterval) -> String {
        reading.locked ? "locked" : reading.quiet >= threshold ? "idle" : "active"
    }

    /// How long until the state could be anything else.
    nonisolated static func wait(after state: String, quiet: TimeInterval, threshold: TimeInterval) -> TimeInterval {
        switch state {
        // Idle once the rest of the quiet has gone by, a second over so the
        // look is never early; a key or the pointer starts it over, and the
        // look then finds that out and waits again.
        case "active": return max(threshold - quiet, 0) + 1
        // The Mac says when it unlocks. This is only for a signal that
        // never came.
        case "locked": return 300
        // Nothing says when someone comes back but their first key or
        // movement, so idle is looked at as often as it always was.
        default: return 15
        }
    }

    func add(_ ear: ExtensionEar, threshold: TimeInterval) {
        ear.threshold = threshold
        if !ears.contains(where: { $0 === ear }) { ears.append(ear) }
        if changes == nil { changes = source.signals.sink { [weak self] in self?.check() } }
        check()
    }

    func remove(_ ear: ExtensionEar) {
        ears.removeAll { $0 === ear }
        if ears.isEmpty { stop() }
    }

    private func stop() {
        timer = nil
        changes = nil
    }

    func check() {
        timer = nil
        ears.removeAll { $0.port.isDisconnected }
        guard !ears.isEmpty else { stop(); return }
        let reading = source.reading
        var next = TimeInterval.infinity
        for ear in ears {
            let state = Self.state(reading, threshold: ear.threshold)
            if state != ear.told {
                ear.told = state
                ear.say(["state": state])
            }
            next = min(next, Self.wait(after: state, quiet: reading.quiet, threshold: ear.threshold))
        }
        guard !ears.isEmpty else { return }
        timer = source.tick(after: next).prefix(1).sink { [weak self] in self?.check() }
    }
}
