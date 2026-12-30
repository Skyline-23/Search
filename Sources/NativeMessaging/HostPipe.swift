import Combine
import Darwin
import EventDelivery
import Foundation
import OSLog
import os

/// Native extension hosts and the direct Passwords helper quit with their
/// application. A separately launched keeper owns a different registry.
/// Pipes finish on their I/O queues, so only membership needs a lock.
/// Process inspection, signals and waits always happen after releasing it.
package final class NativeHosts: Sendable {
    private struct Entry: Sendable {
        weak var pipe: HostPipe?
        init(_ pipe: HostPipe) { self.pipe = pipe }
    }

    private struct Registry: Sendable {
        var closing = false
        var running: [ObjectIdentifier: Entry] = [:]
    }

    private let registry = OSAllocatedUnfairLock(initialState: Registry())

    package init() {}

    fileprivate var closing: Bool { registry.withLock { $0.closing } }

    /// A launch may have been in progress while the app drained its hosts.
    /// In that case the launching thread owns shutdown of that last process.
    fileprivate func add(_ pipe: HostPipe) -> Bool {
        registry.withLock {
            guard !$0.closing else { return false }
            $0.running[ObjectIdentifier(pipe)] = Entry(pipe)
            return true
        }
    }

    fileprivate func remove(_ pipe: HostPipe) {
        registry.withLock { $0.running[ObjectIdentifier(pipe)] = nil }
    }

    package func stopAll(within grace: TimeInterval = 0.3) {
        let pipes = registry.withLock { registry in
            registry.closing = true
            defer { registry.running.removeAll() }
            return registry.running.values.compactMap(\.pipe)
        }
        HostPipe.stop(pipes, within: grace)
    }
}

/// One host program and the framing Chrome uses to talk to it.
package final class HostPipe: Sendable {
    /// Why an app's connection ended (#1122: iCloud Passwords' helper went
    /// after a couple of minutes): the host's name and how, never a message.
    /// `log show --predicate 'subsystem == "com.officecommun.search" AND
    /// category == "ExtensionNative"' --info --last 1h`
    package static let log = Logger(subsystem: "com.officecommun.search", category: "ExtensionNative")

    package struct Refused: LocalizedError {
        package let why: String
        package init(why: String) { self.why = why }
        package var errorDescription: String? { why }
    }

    private let hosts: NativeHosts

    /// How long a host that has exited may leave its output open (a child
    /// of its own still holding it) before the connection ends anyway. Not
    /// for a connected host whose group still runs: that one handed over,
    /// and its connection lasts until its output closes, as in Chrome.
    static let exitGrace: TimeInterval = 1.5
    /// How long a host has, once asked to stop, before it is killed, as in Chrome.
    package static let killGrace: TimeInterval = 2
    /// The most a host may send in one message, as in Chrome; a message to it is held to the same.
    package static let frameCap = 1 << 20

    private let process = Process()
    private let input = Ends()
    private let output = Ends()
    /// Only the output queue advances the frame decoder. It also delivers
    /// the close event after any messages already accepted by the reader.
    private let outputQueue = DispatchQueue(label: "HostPipe.output")
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// A stuck write must never hold the connection's state lock.
    private let inputClosed: OSAllocatedUnfairLock<Bool>
    private let name: String
    private let wholeGroup: Bool

    package enum Event: Sendable { case message(any Sendable), closed }
    private let outputEvents = WorkerEvents<Event>()
    package var events: AnyPublisher<Event, Never> { outputEvents.publisher }

    // The executable may exit before a child closes the pipe or after
    // the port is gone. Keep its log subscription for the process lifetime.
    private let termination = WorkerEvents<String>()
    package var terminations: AnyPublisher<String, Never> { termination.publisher }
    @MainActor package var diagnostics: AnyCancellable?

    private typealias Reply = CheckedContinuation<any Sendable, Error>
    private struct State: Sendable {
        var buffer = Data()
        var waiters: [(id: Int, continuation: Reply)] = []
        var nextWaiter = 0
        enum Launch: Sendable { case ready, starting, done }
        var launch = Launch.ready
        var stopped = false
        var outputClosed = false
        var finished = false
        var ending = false
        /// Foundation starts a new process group for the host. Zero
        /// means its leadership couldn't be confirmed.
        var group: pid_t = 0
        var reader: DispatchSourceRead?
        /// Kernel names and start time identify holders of our pipe ends.
        var ours: Set<UInt64> = []
        var began: UInt64 = 0
    }


    private static var exited: Error { Refused(why: "Native host has exited.") }

    package init(hosts: NativeHosts, program: URL, origin: String, wholeGroup: Bool = true, name: String = "") {
        self.name = name
        inputClosed = OSAllocatedUnfairLock(initialState: !input.made)
        self.hosts = hosts
        self.wholeGroup = wholeGroup
        process.executableURL = program
        process.arguments = [origin]
        process.standardInput = input.fileHandleForReading
        process.standardOutput = output.fileHandleForWriting
        process.standardError = FileHandle.nullDevice
        // A host that is already gone — refused to run, killed as it
        // started — would take the browser with it: writing to its closed
        // pipe raises SIGPIPE. Refused, the write only fails.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    /// A pipe made here rather than with Foundation's `Pipe`, which, with
    /// no descriptor left, gives back no pipe at all, unchecked: the first
    /// write to it then took the whole browser down (an extension asking
    /// its app something, hours into a session). Here the host just can't
    /// start. Each end is closed here, once, when its time comes — the
    /// child's as soon as the child has its own copy, ours when the host is
    /// stopped — never left to whoever last holds the connection (a port
    /// WebKit keeps, with its handlers, kept the pipes open with it).
    final class Ends: Sendable {
        let fileHandleForReading: FileHandle
        let fileHandleForWriting: FileHandle
        let made: Bool
        private let fds: OSAllocatedUnfairLock<[Int32]>

        init() {
            var fds: [Int32] = [-1, -1]
            if Darwin.pipe(&fds) == 0 {
                // Kept out of every other program Search starts meanwhile.
                fds.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
                made = true
            } else {
                made = false
            }
            self.fds = OSAllocatedUnfairLock(initialState: fds)
            fileHandleForReading = FileHandle(fileDescriptor: fds[0], closeOnDealloc: false)
            fileHandleForWriting = FileHandle(fileDescriptor: fds[1], closeOnDealloc: false)
        }

        var reading: Int32 { fds.withLock { $0[0] } }
        var writing: Int32 { fds.withLock { $0[1] } }
        func closeReading() { close(0) }
        func closeWriting() { close(1) }
        /// Runs `body` with the ends as they are, none closing meanwhile.
        func whileOpen<T: Sendable>(_ body: @Sendable (_ reading: Int32, _ writing: Int32) -> T) -> T {
            fds.withLock { body($0[0], $0[1]) }
        }

        private func close(_ end: Int) {
            let fd = fds.withLock { ends in
                defer { ends[end] = -1 }
                return ends[end]
            }
            if fd >= 0 { _ = Darwin.close(fd) }
        }

        deinit { fds.withLock { $0 }.forEach { if $0 >= 0 { _ = Darwin.close($0) } } }
    }

    package func start() throws {
        guard input.made, output.made else {
            throw Refused(why: "Native host could not start: Search has no file descriptors left.")
        }
        guard !hosts.closing, state.withLock({ state in
            guard state.launch == .ready, !state.stopped else { return false }
            state.launch = .starting
            return true
        }) else { throw Self.exited }
        defer {
            let stopped = state.withLock { state in
                state.launch = .done
                return state.stopped
            }
            if stopped { stop() }
        }
        // Read with a source of our own rather than a FileHandle's
        // readabilityHandler: cancelling it closes our end once no read is
        // under way, so the descriptor goes with the host, never later.
        let fd = output.reading
        let ends = output
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: outputQueue)
        source.setEventHandler { [weak self] in
            var bytes = [UInt8](repeating: 0, count: 65_536)
            let count = Darwin.read(fd, &bytes, bytes.count)
            guard let self else { return }
            if count > 0 { return self.take(Data(bytes[0..<count])) }
            if count < 0, errno == EAGAIN || errno == EINTR { return }
            // Its end of the input still tells strays apart (see end).
            self.stopReading()
            self.state.withLock { $0.outputClosed = true }
            self.finish()
            // As in Chrome, a host whose output has closed is done with,
            // even if it runs on.
            self.end()
        }
        source.setCancelHandler { ends.closeReading() }
        state.withLock { $0.reader = source }
        source.resume()
        // A host may exit the moment its last reply is written, before that
        // reply has been read: the end is when its output closes, as in
        // Chrome. But a child of the host's may hold that output open long
        // after, so an exit ends things after a grace in any case.
        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            let (stopped, outputClosed) = self.state.withLock { ($0.stopped, $0.outputClosed) }
            let now = stopped || outputClosed
            let first = stopped ? "stopped by the browser" : outputClosed ? "its output closed first" : "exited on its own"
            let how = process.terminationReason == .uncaughtSignal
                ? "signal \(process.terminationStatus)" : "status \(process.terminationStatus)"
            // A connected host that handed its work to a child of its own
            // and exited (1Password's helper, idea 1689): the child holds
            // its input and output and is the one talking. Chrome ends a
            // connection when the host's output closes, never at the exit
            // of the process it started, so the connection stays, and goes
            // with the whole group when either end lets go (see signal).
            let handedOver = !now && self.handedOver
            self.termination.send("\(how), \(handedOver ? "handed over to a process of its own that holds the connection" : first)")
            if now {
                self.finish()
            } else if !handedOver {
                DispatchQueue.global().asyncAfter(deadline: .now() + Self.exitGrace) { self.finish(); self.end() }
            }
        }
        // The host's start, should it be gone (and reaped) before it can be
        // asked: nothing started earlier is ever taken for a stray.
        var now = timeval()
        gettimeofday(&now, nil)
        let spawning = UInt64(now.tv_sec) * 1_000_000 + UInt64(now.tv_usec)
        do { try process.run() } catch {
            // Every end let go, so nothing keeps a descriptor.
            stopReading()
            closeChildEnds()
            closeInput()
            throw error
        }
        let pid = process.processIdentifier
        // Taken while the child's ends are still ours: the kernel names a
        // pipe's end after its own, so what holds them later can be told.
        let known: Set<UInt64> = wholeGroup ? Set([input.writing, output.reading].compactMap { Self.pipeName(getpid(), $0) }) : []
        let started = wholeGroup ? (Self.began(pid) ?? spawning) : nil
        // The child has its own copies now. Ours held on, its input would
        // never end and its output never close (Foundation's Pipe did this).
        closeChildEnds()
        let group = wholeGroup && pid > 0 && getpgid(pid) == pid ? pid : 0
        state.withLock {
            $0.group = group
            $0.ours = known
            if let started { $0.began = started }
        }
        guard hosts.add(self) else {
            Self.stop([self], within: 0)
            finish()
            throw Self.exited
        }
        if state.withLock({ $0.stopped }) { throw Self.exited }
    }

    private func closeChildEnds() {
        input.closeReading()
        output.closeWriting()
    }

    private func stopReading() {
        state.withLock { $0.reader }?.cancel()
    }

    deinit { stopReading() }

    private func closeInput() {
        inputClosed.withLock { closed in
            guard !closed else { return }
            closed = true
            input.closeWriting()
        }
    }

    /// A connected host's processes that left its group yet still hold the
    /// other end of its pipes: a host may start a child that makes a session
    /// of its own (setsid, as a program going to the background does) and
    /// exit. Such a child is beyond the reach of the group's signals and,
    /// some ignoring the end of their input, ran on after every connection,
    /// one more each time 1Password's extension connected again. Only a
    /// process of this user, started no earlier than the host, and holding an end of a pipe Search made for
    /// this host while Search's end is still open: nothing else can hold it
    /// but what the host started (or handed it to). Never for a one-shot
    /// message, whose host is stopped by its pid only.
    private func strays() -> [(pid: pid_t, began: UInt64)] {
        let (ours, began) = state.withLock { ($0.ours, $0.began) }
        guard wholeGroup, !ours.isEmpty, began > 0 else { return [] }
        // Only through an end of ours still open, and held open for the
        // whole look: once both ends of a pipe have gone the kernel frees
        // it, and a pipe made next anywhere may be given the same name, its
        // holder then taken for ours (the output's end closes as soon as
        // the host's output does, before end looks).
        return input.whileOpen { _, writing in
            output.whileOpen { reading, _ in
                let open = Set([writing, reading].compactMap { Self.pipeName(getpid(), $0) }).intersection(ours)
                guard !open.isEmpty else { return [] }
                return Self.holders(of: open).compactMap { pid in
                    guard let them = Self.began(pid), them >= began else { return nil }
                    return (pid, them)
                }
            }
        }
    }

    /// Signals each stray, unless its pid has since gone to another process.
    private static func signal(_ strays: [(pid: pid_t, began: UInt64)], _ signal: Int32) {
        for stray in strays where began(stray.pid) == stray.began {
            _ = kill(stray.pid, signal)
        }
    }

    private static func alive(_ strays: [(pid: pid_t, began: UInt64)]) -> Bool {
        strays.contains { began($0.pid) == $0.began }
    }

    /// The kernel's name for the pipe end `fd` of `pid` holds, and for the end
    /// at the other side: matched, they say who holds which end of one pipe.
    private static func pipeEnds(_ pid: pid_t, _ fd: Int32) -> (own: UInt64, peer: UInt64)? {
        var info = pipe_fdinfo()
        let size = Int32(MemoryLayout<pipe_fdinfo>.size)
        guard fd >= 0, proc_pidfdinfo(pid, fd, PROC_PIDFDPIPEINFO, &info, size) == size else { return nil }
        return (info.pipeinfo.pipe_handle, info.pipeinfo.pipe_peerhandle)
    }

    private static func pipeName(_ pid: pid_t, _ fd: Int32) -> UInt64? {
        pipeEnds(pid, fd).map(\.own).flatMap { $0 == 0 ? nil : $0 }
    }

    /// When a process of this user started (microseconds), if it runs:
    /// with its pid, what tells it from a later process given the same pid.
    private static func began(_ pid: pid_t) -> UInt64? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid() else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    /// Every other process of this user holding the far end of one of `ends`.
    private static func holders(of ends: Set<UInt64>) -> [pid_t] {
        let me = getpid()
        let room = proc_listpids(UInt32(PROC_UID_ONLY), UInt32(getuid()), nil, 0)
        guard room > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(room) / MemoryLayout<pid_t>.size + 64)
        let got = proc_listpids(UInt32(PROC_UID_ONLY), UInt32(getuid()), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard got > 0 else { return [] }
        var found: [pid_t] = []
        for pid in pids.prefix(Int(got) / MemoryLayout<pid_t>.size) where pid > 0 && pid != me {
            let need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard need > 0 else { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(need) / MemoryLayout<proc_fdinfo>.size + 8)
            let listed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.size))
            guard listed > 0 else { continue }
            let holds = fds.prefix(Int(listed) / MemoryLayout<proc_fdinfo>.size).contains { fd in
                fd.proc_fdtype == UInt32(PROX_FDTYPE_PIPE) && pipeEnds(pid, fd.proc_fd).map { ends.contains($0.peer) } == true
            }
            if holds { found.append(pid) }
        }
        return found
    }

    /// Sends `signal` to the host and to anything it started in its group.
    /// A host may hand its work to a child and exit at once (1Password's
    /// helper was seen to): the browser sees its own child end, while the
    /// one doing the work, now a child of launchd, ran on with nothing to
    /// stop it, one more at each connection, 181 of them in two days (idea
    /// 1549). The group outlives its leader while any of it runs, and its
    /// id isn't given to another process meanwhile, so it is signalled even
    /// after the host itself has gone.
    private func signal(_ signal: Int32) {
        let group = state.withLock { $0.group }
        if group > 0 {
            // Once the host itself has been reaped, a process with the
            // group's id is a newcomer that was given it again: its group
            // isn't ours.
            if !process.isRunning, kill(group, 0) == 0 || errno == EPERM { return }
            _ = kill(-group, signal)
        } else if process.isRunning, process.processIdentifier > 0 {
            _ = kill(process.processIdentifier, signal)
        }
    }

    /// Search is quitting: each host's input closed and SIGTERM to its
    /// group, a moment for them to go, then SIGKILL to what is left. Not
    /// the usual two seconds: the app is on its way out.
    fileprivate static func stop(_ pipes: [HostPipe], within grace: TimeInterval) {
        guard !pipes.isEmpty else { return }
        // Found while our ends are open (see strays).
        let strays = pipes.flatMap { $0.strays() }
        for pipe in pipes {
            pipe.state.withLock {
                $0.stopped = true
                $0.ending = true
            }
            pipe.stopReading()
            // Never waited on: a write stuck on a host that doesn't read
            // holds the input lock until the signals free it (see end).
            pipe.inputClosed.withLockIfAvailable { closed in
                guard !closed else { return }
                closed = true
                pipe.input.closeWriting()
            }
            pipe.signal(SIGTERM)
        }
        signal(strays, SIGTERM)
        let until = Date().addingTimeInterval(grace)
        while Date() < until, pipes.contains(where: { $0.groupRuns }) || alive(strays) { usleep(20_000) }
        pipes.forEach { $0.signal(SIGKILL) }
        signal(strays, SIGKILL)
    }

    /// Whether a host that has exited left a process of its own running in
    /// its group to carry on the connection: only for a connected host
    /// (`wholeGroup`, which is stopped with its group), never for a one-shot
    /// message, whose answer the host itself gives.
    private var handedOver: Bool {
        let group = state.withLock { $0.group }
        guard wholeGroup, !process.isRunning else { return false }
        if group > 0, kill(-group, 0) == 0 { return true }
        // Or to one that left the group and holds the connection (see strays).
        return !strays().isEmpty
    }

    /// Whether the host, or anything left in its group, still runs.
    private var groupRuns: Bool {
        let group = state.withLock { $0.group }
        return group > 0 ? kill(-group, 0) == 0 : process.isRunning
    }

    package func stop() {
        // Never touch the child's handles while Process is copying them.
        // If it is starting, the launcher will complete this stop instead.
        let starting = state.withLock { state in
            state.stopped = true
            return state.launch == .starting
        }
        guard !starting else { return }
        // Nothing more is heard (see take); the reader itself goes in end,
        // once what holds the host's ends has been looked for.
        // Ended too when the host itself has already exited: what it left
        // running in its group goes with it.
        if process.isRunning { end() } else { finish(); end() }
    }

    package func write(_ message: Any) throws {
        let json = try JSONSerialization.data(withJSONObject: message, options: [.fragmentsAllowed])
        guard json.count <= Self.frameCap else { throw Refused(why: "Message too long for a native host") }
        var length = UInt32(json.count).littleEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(json)
        let bytes = frame
        try inputClosed.withLock { closed in
            guard !closed else { throw Self.exited }
            try input.fileHandleForWriting.write(contentsOf: bytes)
        }
    }

    func readOne() async throws -> any Sendable {
        try await withCheckedThrowingContinuation { continuation in
            if wait(continuation) == nil { continuation.resume(throwing: Self.exited) }
        }
    }

    /// Writes `message` and reads the reply. The reply's waiter is in place
    /// before the message goes, so a host quick to answer isn't missed.
    package func request(_ message: any Sendable) async throws -> any Sendable {
        try await withCheckedThrowingContinuation { continuation in
            guard let id = wait(continuation) else { return continuation.resume(throwing: Self.exited) }
            do {
                try write(message)
            } catch {
                // Unless a reply or the end got to it first.
                let pending = state.withLock { state in
                    guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return false }
                    state.waiters.remove(at: index)
                    return true
                }
                if pending { continuation.resume(throwing: error) }
            }
        }
    }

    /// Adds a waiter for the next message, or nil once the connection has ended.
    private func wait(_ continuation: Reply) -> Int? {
        state.withLock { state in
            guard !state.finished else { return nil }
            state.nextWaiter += 1
            state.waiters.append((state.nextWaiter, continuation))
            return state.nextWaiter
        }
    }

    private struct Frames: Sendable {
        var messages: [any Sendable] = []
        var dropped = 0
        var overlong = false

        init(buffer: inout Data) {
            while buffer.count >= 4 {
                let length = Int(buffer.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
                if length > HostPipe.frameCap { overlong = true; buffer = Data(); break }
                guard buffer.count >= 4 + length else { break }
                let body = buffer.subdata(in: 4..<(4 + length))
                buffer.removeSubrange(0..<(4 + length))
                if let message = try? NativeJSON.decode(body) {
                    messages.append(message)
                } else {
                    dropped += 1
                }
            }
        }
    }

    private func take(_ chunk: Data) {
        // Do not hold the state lock across parsing, continuations or sinks.
        // Only this reader adds bytes, even while a large frame is decoded.
        guard var buffer = state.withLock({ state -> Data? in
            guard !state.finished, !state.stopped else { return nil }
            defer { state.buffer = Data() }
            return state.buffer
        }) else { return }
        buffer.append(chunk)
        let frames = Frames(buffer: &buffer)
        let remainder = buffer
        guard let waiting = state.withLock({ state -> [Reply]? in
            guard !state.finished, !state.stopped else { return nil }
            state.buffer = remainder
            let count = min(frames.messages.count, state.waiters.count)
            let replies = state.waiters.prefix(count).map(\.continuation)
            state.waiters.removeFirst(count)
            return replies
        }) else { return }
        for (reply, message) in zip(waiting, frames.messages) { reply.resume(returning: message) }
        for message in frames.messages.dropFirst(waiting.count) { outputEvents.send(.message(message)) }
        // As in Chrome, a host claiming a message past the cap is done with;
        // what it sent before that in the same read is still heard.
        if frames.dropped > 0 {
            Self.log.notice("Host \(self.name, privacy: .public) sent \(frames.dropped, privacy: .public) message(s) that aren't JSON: not passed on")
        }
        if frames.overlong {
            Self.log.notice("Host \(self.name, privacy: .public) announced a message over 1 MB: the connection ends, as in Chrome")
            finish(); end()
        }
    }

    /// Stops the host as Chrome does: its input closed and SIGTERM, then
    /// SIGKILL if it is still running after a grace.
    private func end() {
        let first = state.withLock { state in
            defer { state.ending = true }
            return !state.ending
        }
        guard first else { return }
        // Off the caller's thread: looking for strays takes a moment, and a
        // write stuck on a host that doesn't read holds the input lock until the
        // signals free it. Strays are looked for before our ends close: the
        // kernel forgets which pipe was whose once one end has gone.
        DispatchQueue.global().async {
            let strays = self.strays()
            if !strays.isEmpty {
                Self.log.notice("Host \(self.name, privacy: .public) left \(strays.count, privacy: .public) process(es) outside its group holding its connection: stopped with it")
                Self.signal(strays, SIGTERM)
                DispatchQueue.global().asyncAfter(deadline: .now() + Self.killGrace) { Self.signal(strays, SIGKILL) }
            }
            self.stopReading()
            self.closeInput()
        }
        // The host and its group, even once the host itself has exited:
        // what it left in the group goes with it (see signal).
        signal(SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.killGrace) {
            self.signal(SIGKILL)
            self.hosts.remove(self)
        }
    }

    private func finish() {
        guard let pending = state.withLock({ state -> [Reply]? in
            guard !state.finished else { return nil }
            state.finished = true
            defer { state.waiters.removeAll() }
            return state.waiters.map(\.continuation)
        }) else { return }
        pending.forEach { $0.resume(throwing: Self.exited) }
        outputQueue.async { [outputEvents] in
            outputEvents.send(.closed)
            outputEvents.finish()
        }
    }
}
