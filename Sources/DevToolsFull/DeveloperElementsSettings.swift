import Foundation

/// Settings › Preferences › Elements, as Chrome DevTools has them. The
/// Settings view binds the keys with @AppStorage; the session and the tree
/// read them here.
struct DeveloperElementsSettings {
    let defaults: UserDefaults

    static let userAgentShadowDOMKey = "developerTools.elements.showUserAgentShadowDOM"
    static let commentsKey = "developerTools.elements.showComments"
    static let rulersKey = "developerTools.elements.showRulersOnHover"
    static let detailedTooltipKey = "developerTools.elements.detailedInspectTooltip"
    /// Elements' "Word wrap" (the tree's long lines), kept by DeveloperElementsView.
    static let wordWrapKey = "developerTools.elements.wrapLines"

    private func flag(_ key: String, default value: Bool) -> Bool {
        defaults.object(forKey: key) as? Bool ?? value
    }

    /// The browser's own shadow roots (an <input type=range>'s track and
    /// thumb), off by default as in Chrome.
    var showUserAgentShadowDOM: Bool { flag(Self.userAgentShadowDOMKey, default: false) }
    var showHTMLComments: Bool { flag(Self.commentsKey, default: true) }
    var showRulersOnHover: Bool { flag(Self.rulersKey, default: true) }
    /// The tag, size and colour label beside a highlighted element.
    var detailedInspectTooltip: Bool { flag(Self.detailedTooltipKey, default: true) }
}
