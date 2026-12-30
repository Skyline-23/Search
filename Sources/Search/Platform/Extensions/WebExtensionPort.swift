import Combine
import ExtensionEvents
import WebKit

@available(macOS 15.4, *)
extension WKWebExtension.MessagePort {
    /// WebKit gives each port one pair of handlers. Install them once and
    /// keep the subscription with the connection. Do not queue the untyped
    /// payloads or callbacks across executors.
    func incomingMessages() -> AnyPublisher<Any, Swift.Error> {
        let messages = PassthroughSubject<Any, Swift.Error>()
        messageHandler = { message, _ in
            if let message { messages.send(message) }
        }
        disconnectHandler = { error in
            if let error { messages.send(completion: .failure(error)) }
            else { messages.send(completion: .finished) }
        }
        return messages.eraseToAnyPublisher()
    }
}

@available(macOS 15.4, *)
@MainActor
final class WebExtensionEndpoint: ExtensionEventPort {
    private let port: WKWebExtension.MessagePort

    init(_ port: WKWebExtension.MessagePort) { self.port = port }

    var messages: AnyPublisher<Any, Swift.Error> { port.incomingMessages() }
    var isDisconnected: Bool { port.isDisconnected }

    func deliver(_ event: [String: Any]) { port.sendMessage(event, completionHandler: nil) }

    func stopListening() {
        port.messageHandler = nil
        port.disconnectHandler = nil
        if !port.isDisconnected { port.disconnect() }
    }
}
