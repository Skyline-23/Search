import AppKit
import Combine
import WebKit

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

/// WebKit owns the inbound callbacks. Outbound events are delivered only
/// to a connected port and can be tested without starting a worker.
@MainActor
protocol ExtensionEventPort: AnyObject {
    var isDisconnected: Bool { get }
    func deliver(_ event: [String: Any])
    func stopListening()
}

@available(macOS 15.4, *)
extension WKWebExtension.MessagePort: ExtensionEventPort {
    func deliver(_ event: [String: Any]) { sendMessage(event, completionHandler: nil) }

    func stopListening() {
        messageHandler = nil
        disconnectHandler = nil
        if !isDisconnected { disconnect() }
    }
}

/// One listening context: how to speak to it, and whether it can still hear.
@MainActor
final class ExtensionEar {
    let extensionID: String
    /// A worker's ear goes when the worker does, which WebKit doesn't always say.
    var worker = false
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

@MainActor
protocol ExtensionGroups: AnyObject {
    func visibleGroups() -> Set<GroupWatch.Shape>
}

/// Says "changed" to every listening context when the groups an extension is
/// shown are not what they were.
@MainActor
final class GroupWatch {
    /// A group as an extension sees it change: its title and whether it is
    /// folded, which is all the shim tells (see `shape` there).
    struct Shape: Hashable {
        let id: UUID
        let name: String
        let collapsed: Bool
    }

    private weak var source: (any ExtensionGroups)?
    private let turn: AnyPublisher<Void, Never>
    private var ears: [ExtensionEar] = []
    private var last: Set<Shape> = []
    private var settling: AnyCancellable?

    init(source: any ExtensionGroups, turn: AnyPublisher<Void, Never>) {
        self.source = source
        self.turn = turn
    }

    var isListened: Bool { !ears.isEmpty }

    func add(_ ear: ExtensionEar) {
        ears.removeAll { $0.port.isDisconnected }
        guard !ears.contains(where: { $0 === ear }) else { return }
        if ears.isEmpty { last = source?.visibleGroups() ?? [] }
        ears.append(ear)
    }

    func remove(_ ear: ExtensionEar) {
        ears.removeAll { $0 === ear }
    }

    /// Called wherever a group, or a tab's place in one, may have changed.
    /// Cheap where nobody listens, which is nearly always. Looked at once
    /// the change has been made: the publishers it comes from speak before
    /// it is, and several changes at once (a group closed with its tabs) are
    /// one look.
    func changed() {
        guard !ears.isEmpty, settling == nil else { return }
        settling = turn.prefix(1).sink { [weak self] in self?.settle() }
    }

    private func settle() {
        settling = nil
        ears.removeAll { $0.port.isDisconnected }
        guard !ears.isEmpty, let now = source?.visibleGroups() else { return }
        guard now != last else { return }
        last = now
        for ear in ears { ear.say(["changed": true]) }
    }
}

/// Signals and timer ticks arrive on the main thread. Reading the current
/// state on demand avoids polling a machine with no listening extensions.
@MainActor
protocol IdleSource {
    var reading: IdleWatch.Reading { get }
    var signals: AnyPublisher<Void, Never> { get }
    func tick(after delay: TimeInterval) -> AnyPublisher<Void, Never>
}

/// Tells each listening context when the Mac becomes idle, locked or active
/// again, as chrome.idle does, without anyone asking.
@MainActor
final class IdleWatch {
    struct Reading {
        var locked: Bool
        var quiet: TimeInterval
    }

    private let source: any IdleSource
    private var ears: [ExtensionEar] = []
    private var timer: AnyCancellable?
    private var changes: AnyCancellable?

    init(source: any IdleSource) { self.source = source }

    /// Whether anything is scheduled or observed: never, with nobody listening.
    var isRunning: Bool { timer != nil || changes != nil }

    func state(threshold: TimeInterval) -> String { Self.state(source.reading, threshold: threshold) }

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

@MainActor
struct SystemIdleSource: IdleSource {
    var reading: IdleWatch.Reading {
        IdleWatch.Reading(locked: Self.screenLocked, quiet: Self.quietSeconds)
    }

    var signals: AnyPublisher<Void, Never> {
        let center = DistributedNotificationCenter.default()
        return center.publisher(for: Notification.Name("com.apple.screenIsLocked"))
            .merge(with: center.publisher(for: Notification.Name("com.apple.screenIsUnlocked")))
            .receive(on: DispatchQueue.main)
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    func tick(after delay: TimeInterval) -> AnyPublisher<Void, Never> {
        // Nothing here is urgent. Let the system group this with other wakes.
        Timer.publish(every: delay, tolerance: min(delay / 4, 5), on: .main, in: .default)
            .autoconnect().map { _ in () }.eraseToAnyPublisher()
    }

    static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// Seconds since the last key, click or movement.
    static var quietSeconds: TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

}

/// All extension profiles in a registry share one idle clock. A second
/// registry has a different set of open ports and separate subscriptions.
@MainActor
final class ExtensionWatch {
    @available(macOS 15.4, *)
    static let groupsPort = ExtensionShims.application + ".groups"
    @available(macOS 15.4, *)
    static let idlePort = ExtensionShims.application + ".idle"

    let idle: IdleWatch

    private var touching: AnyCancellable?

    @available(macOS 15.4, *)
    func watchTouches() {
        guard touching == nil else { return }
        let token = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            var view: NSView? = event.type == .keyDown
                ? event.window?.firstResponder as? NSView
                : event.window?.contentView?.superview?.hitTest(event.locationInWindow)
            while let found = view, !(found is WKWebView) { view = found.superview }
            guard let web = view as? WKWebView, let owner = Extensions.owner(of: web), owner.watch === self else { return event }
            if let url = web.url, let scheme = url.scheme, Browser.extensionScheme(scheme), let id = url.host() {
                let scope = owner.scoped(id)
                owner.touched[scope] = Date()
                owner.touchedView[scope] = Extensions.WeakWebView(view: web)
            } else {
                owner.pageTouched = Date()
                owner.pageTouchedView = web
            }
            return event
        }
        if let token { touching = AnyCancellable { NSEvent.removeMonitor(token) } }
    }

    init(activity: any IdleSource) { idle = IdleWatch(source: activity) }

    /// Held from a port's opening until either end lets go.
    private var open: [ObjectIdentifier: ExtensionEar] = [:]

    /// What is being watched for extensions, for the bench: nothing, with
    /// none listening.
    func status(in groups: GroupWatch) -> [String: Any] {
        ["groups": groups.isListened, "idle": idle.isRunning, "ports": open.count]
    }

    /// A port the shim opened to hear of groups or of idleness. Only to an
    /// extension that asked for the permission, as for the calls the shim
    /// makes: what it is told here is no more than it could ask.
    @available(macOS 15.4, *)
    func connect(_ port: WKWebExtension.MessagePort, from context: WKWebExtensionContext, owner: Extensions) throws {
        let id = context.uniqueIdentifier
        let forIdle = port.applicationIdentifier == Self.idlePort
        let permission = forIdle ? "idle" : "tabGroups"
        guard ExtensionShims.allowed(id, context: context).contains(permission) else {
            throw ExtensionShims.Unsupported(what: "The extension never asked for \u{201C}\(permission)\u{201D}")
        }
        sweep()
        let ear = ExtensionEar(extensionID: owner.scoped(id), port: port)
        if !forIdle { ear.groups = owner.groupWatch }
        open[ObjectIdentifier(ear)] = ear
        port.messageHandler = { [weak self, weak ear] message, _ in
            MainActor.assumeIsolated {
                guard let self, let ear else { return }
                guard let hello = message as? [String: Any], hello["listen"] as? Bool == true else { return }
                ear.worker = hello["worker"] as? Bool == true
                ear.say(["listening": true])
                if forIdle {
                    // What it has missed is said again: it starts from active.
                    ear.told = "active"
                    let every = (hello["every"] as? NSNumber)?.doubleValue ?? 60
                    self.idle.add(ear, threshold: every.isFinite ? max(15, every) : 60)
                } else {
                    ear.groups?.add(ear)
                }
            }
        }
        port.disconnectHandler = { [weak self, weak ear] _ in
            MainActor.assumeIsolated {
                if let ear { self?.release(ear) }
            }
        }
        ear.say(["ready": true])
    }

    /// End subscriptions before closing the port, including on worker restart.
    private func release(_ ear: ExtensionEar) {
        ear.groups?.remove(ear)
        idle.remove(ear)
        open[ObjectIdentifier(ear)] = nil
        ear.port.stopListening()
    }

    /// Ports WebKit has let go without a word.
    private func sweep() {
        for ear in open.values where ear.port.isDisconnected { release(ear) }
    }

    /// A worker's ports go with it, and WebKit doesn't always say so (see
    /// ExtensionNative.stopWorkerHosts): as an extension's worker starts
    /// again, the ears its last worker opened are let go.
    func workerGone(of extensionID: String) {
        for ear in open.values where ear.worker && ear.extensionID == extensionID { release(ear) }
    }
}
