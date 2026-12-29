import SwiftUI

/// The strip in one window. A wheel hit test and a measurement of its
/// contents must refer to that same window even if another one resizes.
struct TabStripGeometry {
    var frame: CGRect = .zero
    var overflowing = false
    var contentWidth: CGFloat = 0
}

/// Only a caller drawing an extra strip offscreen asks for these. Its
/// geometry never becomes the wheel target on the window's own strip.
@MainActor
final class TabStripDrawing {
    var bands: [UUID: GroupBand.Drawn] = [:]
    var items: [UUID: CGRect] = [:]
    var titles: [String: DrawnTitle] = [:]

    struct DrawnTitle {
        var text: String
        var size: CGFloat
        var medium = false
        /// Cut in the middle, as a site's name is, rather than at the end.
        var middle = false
        /// Not faded out under the other line.
        var shown = true
        var width: CGFloat = 0
    }
}

private struct TabStripDrawingKey: EnvironmentKey {
    static let defaultValue: TabStripDrawing? = nil
}

extension EnvironmentValues {
    var stripDrawing: TabStripDrawing? {
        get { self[TabStripDrawingKey.self] }
        set { self[TabStripDrawingKey.self] = newValue }
    }
}
