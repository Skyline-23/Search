import Combine
import Foundation
import OSLog
import WebKit

// Chrome's native messaging, for the extensions that talk to an app on this
// Mac — a password manager unlocking with its desktop app, a clipper handing
// a page to a notes app.
//
// Those apps register with Chrome by leaving a small JSON file in Chrome's
// NativeMessagingHosts folder: a name, the program to run, and which
// extensions may run it. Search reads the same files, runs the same program
// with the same argument, and speaks the same protocol — each message a
// four-byte length and a line of JSON, over the program's stdin and stdout.
// A host that lists the extension's id among its allowed origins is run;
// any other is not. Some hosts also check which browser is calling and may
// refuse one they don't know; that is theirs to decide.

@available(macOS 15.4, *)
final class ExtensionNative {
    private let hosts: NativeHosts
    init(hosts: NativeHosts) { self.hosts = hosts }

    static let log = HostPipe.log

    /// "0.21 s": how long after its host started a connection ended. The
    /// moment matters (a port gone a fifth of a second in is the extension's
    /// side going, not the app's), so not rounded to whole seconds.
    static func since(_ start: Date, _ now: Date = Date()) -> String {
        String(format: "%.2f s", now.timeIntervalSince(start))
    }

    /// When each extension's page last lost its web process, and why. An
    /// extension's pages and its worker share one process: a page that
    /// crashes takes the worker's ports to apps down with it, and those
    /// hosts are stopped as the ports go. Kept so the log can say so (a
    /// 1Password page that "kept crashing" left only a closed connection
    /// in its app's log).
    @MainActor private var processEnds: [String: (at: Date, why: String)] = [:]

    /// An extension's page has lost its process (see Dialogs.pageProcessEnded).
    @MainActor
    func processEnded(of extensionID: String, _ why: String) {
        processEnds[extensionID] = (Date(), why)
        let held = pipes.values.filter { $0.extensionID == extensionID }.count
        Self.log.notice("An extension's process ended (\(why, privacy: .public)) with \(held, privacy: .public) port(s) to apps open: they go with it")
    }

    /// Why an extension let go of a port, as far as Search can tell.
    @MainActor
    func letGoReason(of extensionID: String, _ now: Date = Date()) -> String {
        if let end = processEnds[extensionID], abs(now.timeIntervalSince(end.at)) < 3 {
            return "its process had just ended (\(end.why))"
        }
        return "its page or worker closed the port, reloaded or went"
    }

    typealias Refused = HostPipe.Refused

    /// Where Chromium browsers look, per user and for the whole Mac.
    private static var folders: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support")
        // A probe's world reads its own folder first, so a test can run a
        // host of its own without leaving a file in a browser's folder.
        let probe = Store.testing ? [Store.folder.appendingPathComponent("NativeMessagingHosts")] : []
        return probe + [
            support.appendingPathComponent("Google/Chrome/NativeMessagingHosts"),
            support.appendingPathComponent("Chromium/NativeMessagingHosts"),
            support.appendingPathComponent("Microsoft Edge/NativeMessagingHosts"),
            support.appendingPathComponent("BraveSoftware/Brave-Browser/NativeMessagingHosts"),
            support.appendingPathComponent("Arc/User Data/NativeMessagingHosts"),
            URL(fileURLWithPath: "/Library/Google/Chrome/NativeMessagingHosts"),
            URL(fileURLWithPath: "/Library/Application Support/Chromium/NativeMessagingHosts"),
            URL(fileURLWithPath: "/Library/Microsoft/Edge/NativeMessagingHosts"),
            // Read last: a host of the same name that Chrome or the system knows comes first.
            support.appendingPathComponent("Vivaldi/NativeMessagingHosts"),
            support.appendingPathComponent("com.operasoftware.Opera/NativeMessagingHosts"),
        ]
    }

    /// The program for `name`, if one is registered and lets this extension in.
    private static func host(_ name: String, for extensionID: String) throws -> URL {
        guard name.range(of: #"^[a-z0-9_]+(\.[a-z0-9_]+)*$"#, options: .regularExpression) != nil else {
            throw Refused(why: "Invalid native messaging host name")
        }
        let origin = "chrome-extension://\(extensionID)/"
        for folder in folders {
            let file = folder.appendingPathComponent(name + ".json")
            guard let data = try? Data(contentsOf: file),
                  let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let path = manifest["path"] as? String
            else { continue }
            let allowed = manifest["allowed_origins"] as? [String] ?? []
            guard allowed.contains(origin) else {
                throw Refused(why: "Access to the specified native messaging host is forbidden.")
            }
            let program = path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
            guard FileManager.default.isExecutableFile(atPath: program.path) else {
                throw Refused(why: "Specified native messaging host not found.")
            }
            return program
        }
        throw Refused(why: "Specified native messaging host not found.")
    }

    /// `runtime.sendNativeMessage`: run, send one, read one, stop.
    func send(_ message: Any, to name: String, from extensionID: String) async throws -> Any? {
        let program = try Self.host(name, for: extensionID)
        // By its pid only, as in Chrome: a one-shot host is often there to
        // start a program for the user (a player, an editor), which must
        // outlive the answer.
        let pipe = HostPipe(hosts: hosts, program: program, origin: "chrome-extension://\(extensionID)/", wholeGroup: false)
        try pipe.start()
        defer { pipe.stop() }
        return try await pipe.request(message)
    }

    /// How often a worker holding a port to an app is kept, and the slack
    /// macOS has to batch it. Together well inside the 30 seconds after
    /// which WebKit unloads an idle worker.
    private let holdEvery: TimeInterval = 20, holdSlack: TimeInterval = 5

    /// `runtime.connectNative`: run, and keep the two talking until either
    /// end lets go. `hold` keeps the worker that opened the port from going
    /// idle; called now and then for as long as the port is open.
    @MainActor
    func connect(_ port: WKWebExtension.MessagePort, from extensionID: String, scope: String,
                        recovery: ExtensionWorkerRecovery) throws {
        guard let name = port.applicationIdentifier else { throw Refused(why: "No host named") }
        let program = try Self.host(name, for: extensionID)
        // A new port is often a worker starting over; the one before may
        // have left its host behind.
        stopOrphans()
        let pipe = HostPipe(hosts: hosts, program: program, origin: "chrome-extension://\(extensionID)/")
        pipe.name = name
        let started = Date()
        Self.log.notice("Host \(name, privacy: .public) started for a port")
        pipe.diagnostics = pipe.terminations.sink { note in
            Self.log.notice("Host \(name, privacy: .public) ended: \(note, privacy: .public), \(Self.since(started), privacy: .public) after it started")
        }
        // Listened to before it runs: a host may answer at once. One that
        // can't run is let go as one that has exited.
        keep(pipe, for: port, of: scope, name: name, started: started)
        do { try pipe.start() } catch { pipe.stop(); throw error }
        let key = ObjectIdentifier(pipe)
        let worker = recovery.worker(of: extensionID)
        port.messageHandler = { [weak self, weak port, weak recovery] message, _ in
            guard let self, let port, let message, self.pipes[key] != nil else { return }
            // A worker's shim asking whether the port has arrived (see the
            // shim, after its WebSocket): answered here, never passed on.
            if let asked = message as? [String: Any], let word = asked["__searchNative"] {
                // The shim's answer to "alive" (below) is only the worker
                // keeping itself: nothing to say back.
                guard (word as? String) == "here?" else { return }
                self.pipes[key]?.worker = true
                port.sendMessage(["__searchNative": "here"], completionHandler: nil)
                // Asked, it is a worker's port, and WebKit unloads a worker
                // that hasn't posted on a port for two minutes: iCloud
                // Passwords then forgets it was paired and asks for a code
                // again. Chrome keeps a worker with a port to an app alive;
                // here a word on the port now and then, heard only by the
                // shim, has the worker answer on it, which is what WebKit
                // counts.
                // That alone isn't enough: as any one port of a worker's
                // closes (another app's, a page's, the shim's own for a
                // fetch), WebKit forgets every port the worker still has
                // open, whatever is said on them, and unloads it after 30
                // idle seconds. 1Password's, woken by its alarm each
                // minute, was then started and unloaded a thousand times
                // in a day, its host with it, until one start failed and
                // its popup stayed blank (#2592). So the worker is held as
                // well, from now on.
                if self.pipes[key]?.heartbeat == nil {
                    if let worker { recovery?.hold(extensionID, worker: worker) }
                    let timer = Timer.publish(every: self.holdEvery, tolerance: self.holdSlack, on: .main, in: .default)
                    self.pipes[key]?.heartbeat = timer.autoconnect().sink { [weak self, weak port, weak recovery] _ in
                        guard let port, !port.isDisconnected else {
                            self?.pipes[key]?.heartbeat = nil
                            return
                        }
                        if let worker { recovery?.hold(extensionID, worker: worker) }
                        port.sendMessage(["__searchNative": "alive"], completionHandler: nil)
                    }
                }
                return
            }
            do { try pipe.write(message) } catch {
                Self.log.notice("A message to host \(name, privacy: .public) wasn't sent: \(error.localizedDescription, privacy: .public)")
            }
        }
        port.disconnectHandler = { [weak self] error in
            // Said at the default level, as the host's end is: a port the
            // extension lets go a moment after its host started was only
            // in the info log, and the log seemed to say nothing. Said a
            // moment later: WebKit may tell of the port before it tells of
            // the process that took it down.
            let when = Self.since(started), failed = error != nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                Self.log.notice("Port to \(name, privacy: .public) closed by the extension\(failed ? " with an error" : "", privacy: .public): \(self.letGoReason(of: scope), privacy: .public), \(when, privacy: .public) after its host started; its host is stopped")
            }
            self?.pipes[key]?.heartbeat = nil
            pipe.stop()
        }
    }

    /// WebKit doesn't always say when a port goes: an extension unloaded —
    /// taken up afresh, turned off, removed — leaves its worker's ports
    /// disconnected without calling their disconnect handlers. Each host
    /// would run on, with any code prompt it had open, until the browser
    /// quit: iCloud Passwords left a helper behind at every restart. So the
    /// hosts of ports that have gone are stopped here; a port still
    /// connected keeps its own.
    @MainActor
    func stopOrphans() {
        let gone = pipes.values.filter { $0.port.isDisconnected }
        for live in gone {
            Self.log.notice("Stopping host \(live.name, privacy: .public): its port went unannounced (\(self.letGoReason(of: live.extensionID), privacy: .public)), \(Self.since(live.started), privacy: .public) after it started")
            live.pipe.stop()
        }
    }

    /// A worker's ports go with it, yet WebKit, stopping an idle worker and
    /// starting it again on the next page, neither calls their disconnect
    /// handlers nor always has them read as disconnected: each new worker
    /// of 1Password's opened a host and the last one's ran on, dozens in an
    /// afternoon (#1036). So as an extension's worker starts again, the
    /// hosts its last worker opened are stopped, as Chrome stops a host
    /// whose worker has gone. Only a worker's ports ask "here?" (see the
    /// shim), so its pages' ports are left as they are.
    @MainActor
    func stopWorkerHosts(of extensionID: String) {
        let last = pipes.values.filter { $0.worker && $0.extensionID == extensionID }
        for live in last {
            Self.log.notice("Stopping host \(live.name, privacy: .public): the extension's worker started again (\(self.letGoReason(of: extensionID), privacy: .public)), \(Self.since(live.started), privacy: .public) after it started")
            // Its own disconnect handler would log the port as closed by
            // the extension; said above instead. Its keep-alive timer stops
            // itself once the port reads as disconnected.
            live.port.disconnectHandler = nil
            live.pipe.stop()
            if !live.port.isDisconnected { live.port.disconnect() }
        }
    }

    /// Hosts that are connected, held until they end.
    @MainActor
    private struct Connection {
        let pipe: HostPipe
        let port: WKWebExtension.MessagePort
        let extensionID: String
        let name: String
        let started: Date
        let observation: AnyCancellable
        var worker = false
        var heartbeat: AnyCancellable?
    }

    @MainActor private var pipes: [ObjectIdentifier: Connection] = [:]

    @MainActor
    private func keep(_ pipe: HostPipe, for port: WKWebExtension.MessagePort, of extensionID: String,
                     name: String, started: Date) {
        let id = ObjectIdentifier(pipe)
        let observation = pipe.events.receive(on: DispatchQueue.main).sink { [weak self, weak port] event in
            switch event {
            case .message(let message):
                // A reply queued before a reload must never reach the
                // replacement page (idea 797).
                guard let port, !port.isDisconnected else { return }
                port.sendMessage(message, completionHandler: nil)
            case .closed:
                if let port, !port.isDisconnected { port.disconnect() }
                self?.pipes[id] = nil
            }
        }
        pipes[id] = Connection(pipe: pipe, port: port, extensionID: extensionID,
                               name: name, started: started, observation: observation)
    }
}
