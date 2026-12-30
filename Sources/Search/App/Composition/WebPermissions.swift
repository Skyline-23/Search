import Combine
import SitePermissions
import WebKit

/// Trust decisions survive a window closing, but never cross applications.
@MainActor
struct WebPermissions {
    let choices: CaptureChoices
    var trust: TrustAnswers
    var certificates: ClientCertificates
    var siteCertificates: any SiteCertificates
    let portal: CaptivePortal
    let notifications: SiteNotifications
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

    func observe(_ directory: ExtensionDirectory) {
        if #available(macOS 15.4, *) {
            observation = requests.sink { [weak directory] event in
                switch event {
                case .screen(let web): directory?.capture.watchScreen(web)
                case .media(let web, let frame): directory?.capture.watchCapture(web, frame: frame)
                }
            }
        }
    }
}
