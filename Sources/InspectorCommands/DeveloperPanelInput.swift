import Combine

/// An AppKit monitor has to return the original event immediately if no
/// visible panel handled it. Keep delivery synchronous on the UI actor.
/// SwiftUI owns the subscription, so the inspection never retains its views.
@MainActor
package final class DeveloperPanelInput<Command> {
    @MainActor
    package final class Request {
        package let command: Command
        package var handled = false
        init(_ command: Command) { self.command = command }
    }

    private let requests = PassthroughSubject<Request, Never>()
    package private(set) lazy var events = requests.eraseToAnyPublisher()

    package init() {}

    @discardableResult
    package func send(_ command: Command) -> Bool {
        let request = Request(command)
        requests.send(request)
        return request.handled
    }
}
