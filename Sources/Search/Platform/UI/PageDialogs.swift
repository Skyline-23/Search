import AppKit
import Combine
import EventDelivery
import WebKit

/// A prompt belongs to the application presenting it. Answers can be
/// immediate, including a cancellation when no test is listening.
@MainActor
final class PageDialogs {
    typealias Response = NSApplication.ModalResponse

    @MainActor
    final class Probe {
        typealias Question = (prompt: HTTPAuthPrompt, reply: PageReply<Response>)
        private let challenges = PassthroughSubject<Question, Never>()
        var signIns: AnyPublisher<Question, Never> { challenges.eraseToAnyPublisher() }
        var asked: [String] = []
        var stopRepeated = false
        var downloadAgain: String?
        var revealed: [String] = []

        func response(_ prompt: HTTPAuthPrompt) -> Future<Response, Never> {
            asked.append(prompt.alert.messageText)
            return Future { resolve in
                let reply = PageReply<Response>(dismissed: .cancel) { answers in
                    answers.sink { resolve(.success($0)) }
                }
                self.challenges.send((prompt, reply))
            }
        }
    }

    let probe: Probe?
    let replies = OneShotSubscriptions()

    init(probe: Probe?) { self.probe = probe }

    func response(_ alert: NSAlert, over web: WKWebView) -> Future<Response, Never> {
        Future { resolve in
            if let probe = self.probe {
                probe.asked.append(alert.messageText)
                if probe.stopRepeated, alert.showsSuppressionButton { alert.suppressionButton?.state = .on }
                resolve(.success(.cancel))
            } else if let window = Dialogs.window(for: web) {
                alert.beginSheetModal(for: window) { resolve(.success($0)) }
            } else {
                resolve(.success(alert.runModal()))
            }
        }
    }

    func response(_ prompt: HTTPAuthPrompt, over web: WKWebView) -> Future<Response, Never> {
        probe?.response(prompt) ?? response(prompt.alert, over: web)
    }

    func show(_ alert: NSAlert, over web: WKWebView,
              connect: (AnyPublisher<Response, Never>) -> AnyCancellable) {
        replies.observe(response(alert, over: web), using: connect)
    }
}

extension Browser {
    var pageDialogs: PageDialogs { pageServices.handlers.dialogs }
}
