import AppKit
import Combine
import ExtensionEvents
import WebKit

/// All extension profiles in a registry share one idle clock. A second
/// registry has a different set of open ports and separate subscriptions.
@MainActor
final class ExtensionWatch {
    @available(macOS 15.4, *)
    static let groupsPort = ExtensionShims.application + ".groups"
    @available(macOS 15.4, *)
    static let idlePort = ExtensionShims.application + ".idle"

    private let listeners: ExtensionListeners
    var idle: IdleWatch { listeners.idle }

    private var touching: AnyCancellable?

    @available(macOS 15.4, *)
    func watchTouches() {
        guard touching == nil else { return }
        let token = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            var view: NSView? = event.type == .keyDown
                ? event.window?.firstResponder as? NSView
                : event.window?.contentView?.superview?.hitTest(event.locationInWindow)
            while let found = view, !(found is WKWebView) { view = found.superview }
            guard let web = view as? WKWebView, let owner = Extensions.owner(of: web), owner.watch === self else { return event }
            if let url = web.url, let scheme = url.scheme, Browser.extensionScheme(scheme), let id = url.host() {
                let scope = owner.scoped(id)
                owner.touched[scope] = Date()
                owner.touchedView[scope] = Extensions.WeakWebView(view: web)
            } else {
                owner.pageTouched = Date()
                owner.pageTouchedView = web
            }
            return event
        }
        if let token { touching = AnyCancellable { NSEvent.removeMonitor(token) } }
    }

    init(activity: any IdleSource) { listeners = ExtensionListeners(activity: activity) }

    func status(in groups: GroupWatch) -> [String: Any] { listeners.status(in: groups) }

    func workerGone(of extensionID: String) { listeners.workerGone(of: extensionID) }

    /// A port the shim opened to hear of groups or of idleness. Only to an
    /// extension that asked for the permission, as for the calls the shim
    /// makes: what it is told here is no more than it could ask.
    @available(macOS 15.4, *)
    func connect(_ port: WKWebExtension.MessagePort, from context: WKWebExtensionContext, owner: Extensions) throws {
        let id = context.uniqueIdentifier
        let forIdle = port.applicationIdentifier == Self.idlePort
        let permission = forIdle ? "idle" : "tabGroups"
        guard ExtensionShims.allowed(id, context: context).contains(permission) else {
            throw ExtensionShims.Unsupported(what: "The extension never asked for \u{201C}\(permission)\u{201D}")
        }
        listeners.connect(WebExtensionEndpoint(port), extensionID: owner.scoped(id),
                          feed: forIdle ? .idle : .groups(owner.groupWatch))
    }
}
