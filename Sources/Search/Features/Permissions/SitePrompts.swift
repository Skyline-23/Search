import AppKit
import EventDelivery
import WebKit

/// Only this window may settle its pending page questions and capture callbacks.
@MainActor
final class SitePrompts {
    /// Probe-only observations of this window's decisions. A test still
    /// returns denial to WebKit to avoid invoking the macOS pickers.
    var displayAnswered: Int?
    var locationAnswered: WKPermissionDecision?
    var probeLocation: String {
        locationAnswered.map { $0 == .grant ? "granted" : "denied" } ?? ""
    }

    var decide: PageReply<WKPermissionDecision>?
    /// The tab whose card `decide` answers. Leaving it, or it going away,
    /// refuses the card, as the screen's does: Allow must never reach a page
    /// you are no longer looking at.
    weak var decideTab: Tab?
    /// WebKit's screen-sharing answers: deny (0), screen (1), window (2).
    var decideDisplay: PageReply<Int>?
    weak var displayTab: Tab?
    var displayHeld: HeldQuestion?
    var displayRequest: UUID?
    var askedAbout = ""
    var askedRevision: UInt?
    /// alert(), confirm() and prompt() from tabs that weren't in front,
    /// waiting for them to be (see Dialogs.swift).
    var heldDialogs: [Tab.ID: [HeldQuestion]] = [:]
    /// The alert(), confirm() or prompt() up over the window, by the tab
    /// that asked it: it goes with its tab (see Dialogs.swift).
    var askedOver: [Tab.ID: NSAlert] = [:]
    /// The last page that asked over the window, when it was answered, how
    /// many it asked in a row, each the moment the one before was answered,
    /// and whether you told it to stop (Dialogs.swift, showAsked).
    var askedLast: (page: ObjectIdentifier, at: Date, inARow: Int, stopped: Bool)?
    /// Sites asking a tab for a client certificate, and the tabs whose page
    /// you refused one (see ClientCertificates.swift).
    var certificateAsks: [CertificateAsk] = []
    var certificateDeclined: Set<Tab.ID> = []
}
