import Combine
import Foundation

/// Each animation cancels only its own delayed completion.
@MainActor
struct ColumnMotion {
    enum Change {
        case reveal, finishHiding, toggle, folded(Bool)
        case peek(Bool, fromShortcut: Bool)
    }

    private(set) lazy var corners = WindowCorners()
    /// A window can acquire a different browser during a profile trade.
    weak var reveal: FullScreenReveal?

    /// Discard both the region and any outstanding WebKit reply when
    /// the page at the edge changes, without warming unused columns.
    private var edgeRequest: EdgeAsk?
    var edge: EdgeAsk {
        mutating get {
            if let edgeRequest { return edgeRequest }
            let request = EdgeAsk()
            edgeRequest = request
            return request
        }
    }

    mutating func resetEdge() { edgeRequest = nil }

    /// A keyboard reveal stays out when the pointer leaves the column.
    var held = false
    /// When the folded column last put back in is off the page: the end of
    /// its slide, on the system's uptime clock.
    var goneAt: TimeInterval = 0
    var leaveTicket = 0
    var turnTicket = 0
    var sizing: AnyCancellable?
    var redraw: AnyCancellable?
    var foldTicket = 0
    var fadeTicket = 0
}
