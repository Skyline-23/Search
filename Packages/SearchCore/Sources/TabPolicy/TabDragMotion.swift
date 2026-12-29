import Foundation

/// Tab rows use coordinates inside the column. Across the top the
/// gesture is measured outside the scroll and the slot adds the shift.
public struct TabDragMotion: Sendable {
    private let pressY: CGFloat?
    private var scrolled = false
    public private(set) var shift: CGFloat = 0

    public init(vertical: Bool, handY: CGFloat, translation: CGSize) {
        // By the first change the hand has already crossed the drag threshold.
        pressY = vertical ? handY + translation.height : nil
    }

    public mutating func scroll(by amount: CGFloat) {
        guard amount != 0 else { return }
        scrolled = true
        shift += amount
    }

    public func translation(_ reported: CGSize, handY: CGFloat) -> CGSize {
        // Scrolling back to the starting position still needs correction
        // while the reported coordinates catch up to that last step.
        guard scrolled, let pressY else { return reported }
        return CGSize(width: reported.width, height: pressY - handY + shift)
    }
}
