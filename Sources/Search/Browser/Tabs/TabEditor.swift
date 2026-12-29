import Combine
import AppKit

/// The editable tab can differ from the selected one, especially while a menu or
/// delayed double click is pending.
@MainActor
final class TabEditor {
    // These follow the edit across replacement fields. Keep them with
    // this browser so a later window cannot inherit a stale subscription.
    private(set) lazy var anchors = SiteCardAnchors()
    weak var field: NSView?
    var offersWatch: AnyCancellable?
    var siteCardWatch: AnyCancellable?
    var openCard: AnyCancellable?
    var cardStart: (tab: Tab.ID, draft: String)?
    /// The address the edit began with: nothing is offered for that.
    var original = ""
    /// Whether this edit brings the site card under the field: not for a
    /// click with Settings › "Clicking the tab you're on edits its address
    /// only" on; always for Site Information… (SiteCardPanel.follow).
    var useCard = true
    /// A click on the tab you're on, waiting out the double-click time while
    /// Double click to rename could still make it a rename.
    var pendingClick: AnyCancellable?

    /// A field can be replaced during an edit, but a retired window
    /// must not respond to work already scheduled for the next turn.
    func retire() {
        pendingClick = nil
        openCard = nil
        siteCardWatch = nil
        offersWatch = nil
        field = nil
        cardStart = nil
    }
}
