import Foundation

/// A horizontal tab strip reserves space for pins, headings and gaps.
/// The remaining tabs share a width, with extra room for split pages.
/// Calculate both fitting and scrolling from the same set of slots.
public struct StripSizing: Sendable {
    public let fixed: CGFloat
    public let flexibleCount: Int
    private let splits: [Int]

    /// Split page counts describe a subset of the flexible slots.
    public init(fixed: CGFloat, flexibleCount: Int, splits: [Int]) {
        self.fixed = fixed
        self.flexibleCount = flexibleCount
        self.splits = splits
    }

    /// Space reserved while fitting is based on the minimum. A split
    /// can grow further, in which case the measured row must scroll.
    public func fit(in room: CGFloat, within bounds: ClosedRange<CGFloat>) -> CGFloat {
        guard flexibleCount > 0 else { return bounds.upperBound }
        let available = room - fixed - extra(at: bounds.lowerBound)
        return max(bounds.lowerBound, min(bounds.upperBound, available / CGFloat(flexibleCount)))
    }

    public func content(at width: CGFloat) -> CGFloat {
        fixed + CGFloat(flexibleCount) * width + extra(at: width)
    }

    public static func splitWidth(base: CGFloat, pages: Int) -> CGFloat {
        let more = CGFloat(max(0, pages - 2))
        return min(210 + 90 * more, max(136 + 60 * more, base * (1.55 + 0.65 * more)))
    }

    private func extra(at width: CGFloat) -> CGFloat {
        splits.reduce(0) { $0 + (Self.splitWidth(base: width, pages: $1) - width) }
    }
}
