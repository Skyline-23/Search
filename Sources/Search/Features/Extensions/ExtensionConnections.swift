import Combine

/// The port callbacks capture their connection weakly so they cannot keep a session
/// alive after a disconnect. Hold each connection here until its first
/// close event. Unloading closes the ports of just that extension.
@MainActor
final class ExtensionConnections {
    private struct Entry {
        let connection: AnyObject
        let subscription: AnyCancellable
    }

    private var active: [ObjectIdentifier: Entry] = [:]

    func keep(_ connection: AnyObject, until close: PassthroughSubject<Void, Never>) {
        let key = ObjectIdentifier(connection)
        let subscription = close.first().sink { [weak self] in
            self?.active.removeValue(forKey: key)
        }
        active[key] = Entry(connection: connection, subscription: subscription)
    }
}
