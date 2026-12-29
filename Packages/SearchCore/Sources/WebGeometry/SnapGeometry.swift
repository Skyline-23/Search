import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The arithmetic of a capture, apart from any page or screen: what the
/// page said it chose, in its CSS pixels, turned into the rectangle WebKit
/// draws in the web view's points, and how big a picture that makes.
public enum SnapGeometry {
    /// What the layer in the page answers with.
    public struct Choice: Equatable, Sendable {
        public enum Kind: String, Sendable { case area, element, page }

        public let kind: Kind
        /// Where it is in the page's viewport, in CSS pixels. Unused for a
        /// whole page, which is `document` from its top-left corner.
        public let rect: CGRect
        /// How far the page is scrolled.
        public let scroll: CGPoint
        /// The page's full size.
        public let document: CGSize
        /// Where the visual viewport sits in the layout one, and its scale:
        /// a pinch zoom (WKWebView.magnification) moves and scales it.
        public let offset: CGPoint
        public let scale: CGFloat

        public init(kind: Kind, rect: CGRect = .zero, scroll: CGPoint = .zero, document: CGSize = .zero,
                    offset: CGPoint = .zero, scale: CGFloat = 1) {
            self.kind = kind
            self.rect = rect
            self.scroll = scroll
            self.document = document
            self.offset = offset
            self.scale = scale
        }

        /// As the page posts it. Nil for anything else, a cancel included.
        public init?(_ value: Any?) {
            guard let found = value as? [String: Any],
                  let kind = (found["kind"] as? String).flatMap(Kind.init) else { return nil }
            func number(_ key: String) -> CGFloat {
                (found[key] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
            }
            self.init(kind: kind,
                      rect: CGRect(x: number("x"), y: number("y"), width: number("w"), height: number("h")),
                      scroll: CGPoint(x: number("sx"), y: number("sy")),
                      document: CGSize(width: number("dw"), height: number("dh")),
                      offset: CGPoint(x: number("vx"), y: number("vy")),
                      scale: number("vs") > 0 ? number("vs") : 1)
        }
    }

    /// What to ask WebKit for.
    public struct Plan: Equatable, Sendable {
        /// In the web view's points, from its top-left corner. Off the
        /// visible part where the page goes on: WebKit paints that too.
        public let rect: CGRect
        /// The picture's width in points, when it isn't `rect`'s: a whole
        /// page at its own size whatever the pinch zoom, or a picture too
        /// big to hold made smaller.
        public let width: CGFloat?
        /// A page taller than `tallest` points: its top only.
        public let cropped: Bool

        public init(rect: CGRect, width: CGFloat?, cropped: Bool) {
            self.rect = rect
            self.width = width
            self.cropped = cropped
        }
    }

    /// The tallest picture taken, in points: past it, a page that keeps
    /// loading more as it is scrolled has no end.
    public static let tallest: CGFloat = 30_000
    /// The most pixels a picture may have, about 256 MB as WebKit draws it.
    public static let budget: CGFloat = 64_000_000

    /// The page, from its top-left corner, in the viewport's CSS pixels.
    public static func page(_ choice: Choice) -> CGRect {
        CGRect(origin: CGPoint(x: -choice.scroll.x, y: -choice.scroll.y), size: choice.document)
    }

    /// CSS pixels in the viewport to the web view's points: the pinch zoom
    /// moves and scales the visual viewport, and page zoom (⌘+) makes each
    /// CSS pixel bigger.
    public static func view(_ css: CGRect, _ choice: Choice, zoom: CGFloat) -> CGRect {
        let factor = choice.scale * zoom
        return CGRect(x: (css.minX - choice.offset.x) * factor, y: (css.minY - choice.offset.y) * factor,
                      width: css.width * factor, height: css.height * factor)
    }

    /// Nil when there is nothing there to take: a click on nothing, an
    /// area dragged off the page.
    public static func plan(_ choice: Choice, zoom: CGFloat, backing: CGFloat,
                            tallest: CGFloat = SnapGeometry.tallest, budget: CGFloat = SnapGeometry.budget) -> Plan? {
        let page = page(choice)
        // A page that says it has no size is its viewport.
        let bounds = page.width > 0 && page.height > 0 ? page : choice.rect
        let css = choice.kind == .page ? bounds : choice.rect.intersection(bounds)
        guard !css.isNull, css.width >= 2, css.height >= 2 else { return nil }
        var rect = view(css, choice, zoom: zoom).integral
        guard rect.width >= 2, rect.height >= 2 else { return nil }

        // Its size with no pinch zoom: a whole page is taken at that, a part
        // as you see it.
        let pinch = max(choice.scale, 0.01)
        var cropped = false
        if rect.height / pinch > tallest {
            rect.size.height = (tallest * pinch).rounded(.down)
            cropped = true
        }
        var width = choice.kind == .page ? (rect.width / pinch).rounded() : rect.width
        let height = width / rect.width * rect.height
        let pixels = width * height * backing * backing
        if pixels > budget {
            width = (width * (budget / pixels).squareRoot()).rounded(.down)
        }
        return Plan(rect: rect, width: width == rect.width ? nil : max(width, 1), cropped: cropped)
    }

    /// A whole page, from the PDF WebKit makes of it: how big to draw it.
    /// takeSnapshot draws only what the page has on screen, and leaves the
    /// rest of a long page white; a PDF of the page is the whole document.
    /// `size` is the part drawn, in points, from the page's top: all of it,
    /// or `tallest` of it. `scale` is pixels a point: the screen's, or less
    /// for a picture past `budget`. Nil for a page with no size.
    public static func raster(_ page: CGSize, backing: CGFloat, tallest: CGFloat = SnapGeometry.tallest,
                              budget: CGFloat = SnapGeometry.budget) -> (size: CGSize, scale: CGFloat, cropped: Bool)? {
        guard page.width >= 2, page.height >= 2 else { return nil }
        let size = CGSize(width: page.width.rounded(.down), height: min(page.height, tallest).rounded(.down))
        var scale = backing
        let pixels = size.width * size.height * scale * scale
        if pixels > budget { scale = (budget / (size.width * size.height)).squareRoot() }
        return (size, scale, page.height > tallest)
    }
}
