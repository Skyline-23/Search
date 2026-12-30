import Combine
import Foundation

// Tab group and idle events, told as they happen.
//
// WebKit has neither chrome.tabGroups' events nor chrome.idle.onStateChanged,
// so the shim made them up by asking: the groups every 3 s and the idle state
// every 15 s, for as long as an extension listened. Each ask was a native
// call and a wake of the extension's worker, round the clock, whether or
// not anything had changed.
//
// Search knows when a group is made, renamed, folded or emptied, and when the
// Mac goes quiet or locks, so a context that listens opens a native port
// here and Search speaks on it when there is something to say. The groups
// are still told as before — the shim asks for them and works out what
// changed — only now it is asked when they have, not every few seconds.
// Nobody listening, nothing runs: no timer, no observer, no reading.
//
// The shim says hello on a new port until it is answered, as the socket
// does (see ExtensionSocket): WebKit drops what a worker posts in a port's
// first moments, and what Search posts in them is often lost too. So the
// answer to a hello, "listening", is sent every time, and what the shim
// may have missed is sent again with it.

/// A single listener owns this stream. Delivery and disconnection are
/// synchronous on the main actor, including a disconnect during a reply.
@MainActor
package protocol ExtensionEventPort: AnyObject {
    var messages: AnyPublisher<Any, Error> { get }
    var isDisconnected: Bool { get }
    func deliver(_ event: [String: Any])
    func stopListening()
}

/// One listening context: how to speak to it, and whether it can still hear.
@MainActor
final class ExtensionEar {
    let extensionID: String
    /// A worker's ear goes when the worker does, which WebKit doesn't always say.
    var worker = false
    var input: AnyCancellable?
    weak var groups: GroupWatch?
    let port: any ExtensionEventPort
    /// Idle only: how long the Mac must be quiet to be idle for this context,
    /// and the state it was last told (the shim starts from "active").
    var threshold: TimeInterval = 60
    var told = "active"

    init(extensionID: String, port: any ExtensionEventPort) {
        self.extensionID = extensionID
        self.port = port
    }

    func say(_ event: [String: Any]) {
        if !port.isDisconnected { port.deliver(event) }
    }
}

/// Each registry owns its listeners. Group state belongs to the profile,
/// and the registry only keeps a weak link to it through each ear.
@MainActor
package final class ExtensionListeners {
    package enum Feed {
        case groups(GroupWatch)
        case idle
    }

    package let idle: IdleWatch

    package init(activity: any IdleSource) { idle = IdleWatch(source: activity) }

    isolated deinit {
        for ear in open.values { release(ear) }
    }

    /// Held from a port's opening until either end lets go.
    private var open: [ObjectIdentifier: ExtensionEar] = [:]

    /// What is being watched for extensions, for the bench: nothing, with
    /// none listening.
    package func status(in groups: GroupWatch) -> [String: Any] {
        ["groups": groups.isListened, "idle": idle.isRunning, "ports": open.count]
    }

    /// The app verifies the extension's permission before handing us its port.
    package func connect(_ port: any ExtensionEventPort, extensionID: String, feed: Feed) {
        sweep()
        guard !port.isDisconnected else { return }
        let ear = ExtensionEar(extensionID: extensionID, port: port)
        let forIdle: Bool
        switch feed {
        case let .groups(groups):
            ear.groups = groups
            forIdle = false
        case .idle:
            forIdle = true
        }
        open[ObjectIdentifier(ear)] = ear
        ear.input = port.messages.sink(
            receiveCompletion: { [weak self, weak ear] _ in
                if let ear { self?.release(ear) }
            },
            receiveValue: { [weak self, weak ear] message in
                guard let self, let ear, let hello = message as? [String: Any],
                      hello["listen"] as? Bool == true else { return }
                ear.worker = hello["worker"] as? Bool == true
                ear.say(["listening": true])
                guard self.open[ObjectIdentifier(ear)] != nil else { return }
                if forIdle {
                    // What it has missed is said again: it starts from active.
                    ear.told = "active"
                    let every = (hello["every"] as? NSNumber)?.doubleValue ?? 60
                    self.idle.add(ear, threshold: every.isFinite ? max(15, every) : 60)
                } else {
                    ear.groups?.add(ear)
                }
            }
        )
        ear.say(["ready": true])
    }

    /// End subscriptions before closing the port, including on worker restart.
    private func release(_ ear: ExtensionEar) {
        guard open.removeValue(forKey: ObjectIdentifier(ear)) != nil else { return }
        ear.input = nil
        ear.groups?.remove(ear)
        idle.remove(ear)
        ear.port.stopListening()
    }

    /// Ports WebKit has let go without a word.
    private func sweep() {
        for ear in open.values where ear.port.isDisconnected { release(ear) }
    }

    /// A worker's ports go with it, and WebKit doesn't always say so (see
    /// ExtensionNative.stopWorkerHosts): as an extension's worker starts
    /// again, the ears its last worker opened are let go.
    package func workerGone(of extensionID: String) {
        for ear in open.values where ear.worker && ear.extensionID == extensionID { release(ear) }
    }
}
