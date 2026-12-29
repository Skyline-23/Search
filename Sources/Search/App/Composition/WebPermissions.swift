import Combine
import WebKit

/// Trust decisions survive a window closing, but never cross applications.
@MainActor
struct WebPermissions {
    let choices: CaptureChoices
    var trust: TrustAnswers
    var certificates: ClientCertificates
    let portal: CaptivePortal
    let notifications: () -> SiteNotifications
}

/// The frame is valid for the duration of WebKit's call. Deliver it
/// synchronously and never cache it or replay it to a later observer.
@MainActor
final class WebCaptureEvents {
    enum Event {
        case screen(WKWebView)
        case media(WKWebView, WKFrameInfo)
    }

    private let events = PassthroughSubject<Event, Never>()
    private var observation: AnyCancellable?
    var requests: AnyPublisher<Event, Never> { events.eraseToAnyPublisher() }

    func send(_ event: Event) { events.send(event) }

    static func observingExtensions() -> WebCaptureEvents {
        let capture = WebCaptureEvents()
        if #available(macOS 15.4, *) {
            capture.observation = capture.requests.sink { event in
                switch event {
                case .screen(let web): ExtensionCapture.shared.watchScreen(web)
                case .media(let web, let frame): ExtensionCapture.shared.watchCapture(web, frame: frame)
                }
            }
        }
        return capture
    }
}
