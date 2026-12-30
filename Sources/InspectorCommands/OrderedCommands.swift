/// An inspector command carries the data for one operation. The queue
/// supplies its receiver only while the operation is running.
@MainActor
package protocol InspectionCommand {
    associatedtype Receiver: AnyObject
    func deliver(to receiver: Receiver) async
}

/// Drain in order, including commands sent while awaiting a page reply.
/// One consumer belongs to one inspection. Closing it drops waiting work
/// without retaining a chain of tasks or any closures supplied by views.
@MainActor
package final class OrderedCommands<Command: InspectionCommand> {
    private weak var receiver: Command.Receiver?
    private var pending: [Command] = []
    private var runner: Task<Void, Never>?

    package init(_ receiver: Command.Receiver) {
        self.receiver = receiver
    }

    deinit { runner?.cancel() }

    package func send(_ command: Command) {
        guard receiver != nil else { return }
        pending.append(command)
        startIfNeeded()
    }

    package func cancel() {
        pending.removeAll()
        runner?.cancel()
    }

    package func settled() async {
        while let current = runner { await current.value }
    }

    private func takeBatch() -> [Command]? {
        guard !pending.isEmpty else { return nil }
        defer { pending = [] }
        return pending
    }

    private func startIfNeeded() {
        guard runner == nil, !pending.isEmpty else { return }
        runner = Task { [weak self] in
            while !Task.isCancelled, let batch = self?.takeBatch() {
                for command in batch {
                    guard !Task.isCancelled, let receiver = self?.receiver else { break }
                    await command.deliver(to: receiver)
                }
            }
            // A replacement may already be waiting for a cancelled operation
            // to return. Never run the two side by side.
            self?.runner = nil
            self?.startIfNeeded()
        }
    }
}
