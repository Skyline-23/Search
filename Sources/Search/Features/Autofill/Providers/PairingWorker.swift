/// Only the encoding preference crosses from the helper. The connection,
/// cancellation state and responses stay with their main-actor owner.
protocol PairingPreparing: Sendable {
    func client(base64: Bool) async -> SRPClient
}

actor PairingWorker: PairingPreparing {
    func client(base64: Bool) -> SRPClient {
        SRPClient(base64: base64)
    }
}
