import Combine
import Foundation

/// Each animation cancels only its own delayed completion.
@MainActor
struct ColumnMotion {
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
