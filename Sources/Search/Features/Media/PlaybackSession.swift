import AppKit
import Combine
import WebKit

/// The media session keeps track of lifted frames and their destination during
/// window changes.
@MainActor
final class PlaybackSession {
    var holds = PlayerHolds()
    /// Another app in front: the video comes along, as in Arc (Settings ›
    /// General). Only one lifted this way goes home on its own when Search
    /// comes back.
    var liftedAway = false
    var liftedOffscreen = false
    var windowWasParked = false
    /// Watching the window while the app is left with the window still in view.
    var watchingAwayMove = false
    var awayWatch: NSObjectProtocol?
    /// `pictured` went there because its page was scrolled past it: it comes
    /// back when it is in sight again, not when its tab is.
    var scrolledOut = false
    /// The messages used by hidden probes in place of a real PiP window.
    var scrollObservations: [Bool] = []
    /// The subframe holding `pictured`, when the video lives in an iframe (#851).
    var picturedFrame: WKFrameInfo?
    /// The subframe holding `floating`, when the video lives in an iframe (#851).
    var floatingFrame: WKFrameInfo?
    /// The page as it was when its video went out, for covering the tab with
    /// while it lands.
    var leftAs: (tab: Tab.ID, picture: NSImage)?
    /// The tab covered now, and with what, until its page has settled.
    var landed: (tab: Tab.ID, picture: NSImage)?
    let landing = Settling()
    var landingReceipt: AnyCancellable?
}
