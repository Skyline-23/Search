import Combine

/// A connection can end while posting its first reply. Install the lifetime
/// observer before allowing the connection to receive or send anything.
@MainActor
package protocol ExtensionConnection: AnyObject {
    var closed: AnyPublisher<Void, Never> { get }
    func listen()
    func disconnect()
}

/// Profile-scoped ownership. The WebKit callbacks capture each connection
/// weakly. An unload ends only that profile's outstanding work.
@MainActor
package final class ExtensionConnections {
    private struct Entry {
        let connection: any ExtensionConnection
        var observation: AnyCancellable?
    }

    private var active: [ObjectIdentifier: Entry] = [:]

    package init() {}

    isolated deinit {
        for entry in active.values {
            entry.observation?.cancel()
            entry.connection.disconnect()
        }
    }

    package func open(_ connection: any ExtensionConnection) {
        let key = ObjectIdentifier(connection)
        guard active[key] == nil else { return }
        active[key] = Entry(connection: connection)
        let observation = connection.closed.first().replaceEmpty(with: ()).sink { [weak self] in
            self?.active.removeValue(forKey: key)
        }
        // An already completed publisher removed the entry synchronously.
        guard active[key] != nil else { return }
        active[key]?.observation = observation
        connection.listen()
    }
}
