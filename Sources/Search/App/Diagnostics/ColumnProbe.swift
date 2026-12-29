import Foundation

/// On a test run, keep only the layout that belongs to this window.
/// The sidebar, its address line and offscreen folder probes all use
/// the same coordinate owner. Changes never invalidate the SwiftUI tree.
@MainActor
final class ColumnProbe {
    var measured: [String: CGFloat] = [:]
    var liveRows: [UUID: CGRect] = [:]
    var newTabRow: CGRect?
    var namingRow: CGRect?
    var window: [String: CGFloat] = [:]
    var keepLines = 0

    // Kind, depth, title and fold state, plus each row in the list's space.
    var drawnPinLines: [[Any]] = []
    var drawnPinFrames: [UUID: CGRect] = [:]
    var drawnPinTop: CGFloat?

    var address: (label: CGRect, wants: CGFloat)?
    var line: CGRect?
    var look: AddressLine.Look?
}
