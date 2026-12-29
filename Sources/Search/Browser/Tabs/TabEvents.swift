import Combine
import WebKit

@MainActor
protocol TabEventRecipient: AnyObject {
    func receive(_ event: TabEvent, from tab: Tab)
    // Menu validation needs an answer during the AppKit call.
    var menuSearchEngine: String? { get }
    func isBookmarked(_ tab: Tab) -> Bool
    func groundTitle(_ tab: Tab) -> String?
    func pictureItems(for tab: Tab, at url: URL) -> [NSMenuItem]
}

enum TabNotice {
    case zoom(Int), noArticle

    var text: String {
        switch self {
        case .zoom(let value): return "\(value)%"
        case .noArticle: return "Nothing to read on this page"
        }
    }
}

enum TabEvent {
    case playback(noisy: Bool, stilled: Bool)
    case remember, blankChanged, twins
    case title(String)
    case keys, link(String?), notice(TabNotice)
    case pictureMenu(URL), image(URL, copy: Bool), bookmark, ground, addExtension
    case search(String), goTo(URL), history(URL, foreground: Bool)
    case openLink(URL, Tab.LinkClick), fileLink(URL, blank: Bool), cross(URL)
    case pick(Veil), shape(Veil), pickEnd, pickTrouble(String)
    case field(CGRect?, passwords: Bool, name: Bool, wide: Bool, code: Bool, fill: Tab.Fill?)
    case codeFocus(WKFrameInfo, field: String?)
    case credentials(PageFormSession.Offer), card(host: String, fields: [String: String])
}

/// A window subscribes once. Its tabs hold weak references to this route,
/// never to a collection of sinks in the window. Moving a tab changes the
/// recipient in one assignment. There is no replay and no retained tab.
@MainActor
final class TabEvents {
    private(set) weak var recipient: (any TabEventRecipient)?
    // Form events have one recipient. No other feature can subscribe or
    // inspect a previous submission.
    private let messages = PassthroughSubject<(Tab, TabEvent), Never>()
    private let delivery: AnyCancellable

    init(_ recipient: any TabEventRecipient) {
        self.recipient = recipient
        delivery = messages.sink { [weak recipient] tab, event in
            recipient?.receive(event, from: tab)
        }
    }

    func send(_ event: TabEvent, from tab: Tab) {
        messages.send((tab, event))
    }
}

extension Tab {
    func report(_ event: TabEvent) { events?.send(event, from: self) }
}
