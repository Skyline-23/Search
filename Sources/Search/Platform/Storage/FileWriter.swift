import Foundation
import os

/// Capture values on the owner actor. Pruning, encoding and I/O belong to
/// the writer, which cannot call back into live window or tab state.
protocol FileSnapshot: Sendable {
    func encoded() -> Data?
}

/// A quit-time save can overtake background work, even one for the same
/// file. Only a final commit to that file may briefly delay it. In
/// particular, never wait on another file's encoder or backup while
/// scheduling a save on the UI thread.
final class FileWriter: Sendable {
    private struct JSON<Value: Encodable & Sendable>: FileSnapshot {
        let value: Value
        let iso8601: Bool

        func encoded() -> Data? {
            let encoder = JSONEncoder()
            if iso8601 { encoder.dateEncodingStrategy = .iso8601 }
            return try? encoder.encode(value)
        }
    }

    private struct Ticket: Sendable {
        let number: UInt64
        let commit: NSLock
    }

    /// An older encoder can still be running after its replacement finishes
    /// or fails. Keep the very same commit lock until *all* work has left.
    private struct Pending: Sendable {
        let latest: Ticket
        var active: Int
    }

    private struct State: Sendable {
        var next: UInt64 = 0
        var pending: [URL: Pending] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "search.disk", qos: .utility)
    private let backups: (any ProfileFileBackups)?

    init(backups: (any ProfileFileBackups)?) {
        self.backups = backups
    }

    var pendingFileCount: Int { state.withLock { $0.pending.count } }

    private func reserve(_ file: URL) -> Ticket {
        state.withLock { state in
            state.next &+= 1
            let prior = state.pending[file]
            let ticket = Ticket(number: state.next, commit: prior?.latest.commit ?? NSLock())
            state.pending[file] = Pending(latest: ticket, active: (prior?.active ?? 0) + 1)
            return ticket
        }
    }

    private func current(_ ticket: Ticket, at file: URL) -> Bool {
        state.withLock { $0.pending[file]?.latest.number == ticket.number }
    }

    private func finish(_ file: URL) {
        state.withLock { state in
            guard var pending = state.pending[file] else { return }
            pending.active -= 1
            state.pending[file] = pending.active == 0 ? nil : pending
        }
    }

    func writeJSON<Value: Encodable & Sendable>(_ value: Value, to file: URL, now: Bool = false, iso8601: Bool = false) {
        write(JSON(value: value, iso8601: iso8601), to: file, now: now)
    }

    func write(_ snapshot: some FileSnapshot, to file: URL, now: Bool = false) {
        let ticket = reserve(file)
        if now {
            save(snapshot, to: file, ticket: ticket)
        } else {
            queue.async { self.save(snapshot, to: file, ticket: ticket) }
        }
    }

    private func save(_ snapshot: some FileSnapshot, to file: URL, ticket: Ticket) {
        defer { finish(file) }
        guard current(ticket, at: file), let data = snapshot.encoded(), current(ticket, at: file) else { return }
        let folder = file.deletingLastPathComponent()
        let scratch = folder.appendingPathComponent(".\(file.lastPathComponent).\(ticket.number).writing")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: scratch)
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            return
        }
        // A copy of the latest version belongs to the same transaction as
        // its rename. The coordinator lock above never spans a file access.
        let saved = ticket.commit.withLock {
            guard current(ticket, at: file) else { return false }
            backups?.before(replacing: file, bytes: data.count)
            guard current(ticket, at: file), rename(scratch.path, file.path) == 0 else { return false }
            backups?.wrote(file, data)
            return true
        }
        if !saved { try? FileManager.default.removeItem(at: scratch) }
    }

    /// Set a session aside before the owning space disappears. A pending
    /// encoder may finish later, but can no longer publish to this path.
    func retire(_ file: URL, removing remove: (URL) -> Void) {
        let ticket = reserve(file)
        defer { finish(file) }
        ticket.commit.withLock {
            guard current(ticket, at: file) else { return }
            remove(file)
        }
    }

    func remove(_ file: URL) {
        let ticket = reserve(file)
        queue.async { [self] in
            defer { finish(file) }
            ticket.commit.withLock {
                guard current(ticket, at: file) else { return }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func recover(_ file: URL, reads: (Data) -> Bool) -> Data? {
        guard let backups else {
            Store.quarantine(file)
            return nil
        }
        return backups.restore(file, reads: reads)
    }

    func drain() { queue.sync {} }
}
