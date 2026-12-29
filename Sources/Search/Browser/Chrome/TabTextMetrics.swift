import AppKit

/// The strip, group editor and split-page label must agree on the
/// space reserved for each name. Keep the two small measurement caches
/// with their window registry. They retain no tab or view.
@MainActor
final class TabTextMetrics {
    private struct Port: Hashable {
        let size: CGFloat
        let text: String
    }

    private var headings: [String: CGFloat] = [:]
    private var ports: [Port: CGFloat] = [:]
    private lazy var headingFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    /// The fit probe can simulate the font metrics of another macOS.
    var testShortfall: CGFloat = 0

    func heading(_ name: String, numbered: Bool = false) -> CGFloat {
        let text: CGFloat
        if let known = headings[name] {
            text = known
        } else {
            text = ceil((name as NSString).size(withAttributes: [.font: headingFont]).width)
            if headings.count > 500 { headings.removeAll() }
            headings[name] = text
        }
        return text + 20 + (numbered ? 23 : 0) - testShortfall
    }

    /// The open lock and the explicit port beside a site name.
    func besideName(_ rest: AtRest, size: CGFloat) -> CGFloat {
        let lock: CGFloat = rest.kind == .notSecure ? size + 2 : 0
        guard !rest.tail.isEmpty else { return lock }
        let key = Port(size: size, text: rest.tail)
        if let known = ports[key] { return lock + known }
        let width = ceil((rest.tail as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width)
        if ports.count > 200 { ports.removeAll() }
        ports[key] = width
        return lock + width
    }
}
