import AppKit
import Combine
import PageRendering
import WebKit

// Develop › Capture screenshot, Capture full size screenshot and Capture node
// screenshot, as Chrome DevTools has them in its command menu (the node one
// also in the Elements panel's menu on a node). Each is a PNG at the
// screen's resolution, written only where a save panel says, under the name
// "Screenshot <host> <date>.png". Nothing is written anywhere else, nothing
// goes on the clipboard and nothing is sent anywhere.
//
// Took the place of Search's Capture… (Snap.swift): its arithmetic for a
// whole page is kept here. takeSnapshot paints only what the page has on
// screen and leaves the rest of a long page white, so a full size
// screenshot is drawn from the PDF WebKit makes of the whole document.

enum DeveloperScreenshot {
    /// "Screenshot example.com 2026-11-22 at 14.03.22.png". No host for a
    /// private tab's, which would give the site away in the Downloads folder.
    static func fileName(host: String?, date: Date = Date(), in zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        var site = host ?? ""
        if site.hasPrefix("www.") { site.removeFirst(4) }
        site = String(site.map { "/\\:?*\"<>|".contains($0) ? "_" : $0 })
        return ["Screenshot", site, format.string(from: date)].filter { !$0.isEmpty }.joined(separator: " ") + ".png"
    }

    /// Written where the save panel says, if it isn't cancelled.
    @MainActor
    static func save(_ png: Data, host: String?) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName(host: host)
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let file = panel.url else { return }
        await write(png, to: file)
    }

    @concurrent private static func write(_ png: Data, to file: URL) async {
        try? png.write(to: file, options: .atomic)
    }

    /// The rectangle dragged from `start` to `end`, kept inside `bounds`;
    /// nil when it is too small to be a picture (a click, not a drag).
    static func area(from start: CGPoint, to end: CGPoint, in bounds: CGRect) -> CGRect? {
        let dragged = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                             width: abs(end.x - start.x), height: abs(end.y - start.y))
        let kept = dragged.intersection(bounds).integral
        guard !kept.isNull, kept.width >= 2, kept.height >= 2 else { return nil }
        return kept
    }
}

/// The layer Capture area screenshot puts over the page while a rectangle
/// is dragged: the page dimmed, the rectangle clear with a border and its
/// size beside it.
@MainActor
final class DeveloperAreaCapture: NSView {
    private var start: CGPoint?
    private var current: CGPoint?
    private let selected = PassthroughSubject<CGRect, Never>()
    var selections: AnyPublisher<CGRect, Never> { selected.eraseToAnyPublisher() }
    private weak var previousResponder: NSResponder?

    /// Only a completed drag publishes a rectangle. Replacing or
    /// cancelling the overlay just finishes the current subscription.
    static func begin(on web: NSView) -> DeveloperAreaCapture {
        web.subviews.compactMap { $0 as? DeveloperAreaCapture }.forEach { $0.end(nil) }
        let layer = DeveloperAreaCapture(frame: web.bounds)
        layer.autoresizingMask = [.width, .height]
        layer.previousResponder = web.window?.firstResponder
        web.addSubview(layer)
        web.window?.makeFirstResponder(layer)
        layer.setAccessibilityRole(.layoutArea)
        layer.setAccessibilityLabel("Drag to capture an area of the page. Press Escape to cancel.")
        return layer
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private var selection: CGRect? {
        guard let start, let current else { return nil }
        return DeveloperScreenshot.area(from: start, to: current, in: bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.3).setFill()
        let shade = NSBezierPath(rect: bounds)
        if let selection {
            shade.append(NSBezierPath(rect: selection))
            shade.windingRule = .evenOdd
        }
        shade.fill()
        guard let selection else { return }
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
        let label = "\(Int(selection.width)) × \(Int(selection.height))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = label.size(withAttributes: attributes)
        var origin = CGPoint(x: selection.minX, y: selection.maxY + 4)
        if origin.y + size.height + 4 > bounds.maxY { origin.y = selection.minY - size.height - 8 }
        let back = CGRect(x: origin.x, y: origin.y, width: size.width + 8, height: size.height + 4)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: back, xRadius: 3, yRadius: 3).fill()
        label.draw(at: CGPoint(x: back.minX + 4, y: back.minY + 2), withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        guard let selection, let web = superview else { return end(nil) }
        end(convert(selection, to: web))
    }

    override func rightMouseDown(with event: NSEvent) { end(nil) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { end(nil) } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { end(nil) }

    private func end(_ rect: CGRect?) {
        guard superview != nil else { return }
        let window = self.window
        removeFromSuperview()
        if let previousResponder, window?.firstResponder == nil || window?.firstResponder === window {
            window?.makeFirstResponder(previousResponder)
        }
        if let rect { selected.send(rect) }
        selected.send(completion: .finished)
    }
}

/// The optional package also runs with a v1 host that has no renderer.
actor InspectorRenderer {
    func png(_ source: PageRaster.Source) throws -> Data {
        try PageRaster.png(source)
    }
}

/// One interaction belongs to one inspected document. The dock shares
/// only the rasterizer across inspections, never a selection or a task.
@MainActor
final class InspectorCaptures {
    private let renderer: InspectorRenderer
    private var area: DeveloperAreaCapture?
    private var selection: AnyCancellable?
    private var task: Task<Void, Never>?

    init(renderer: InspectorRenderer) {
        self.renderer = renderer
    }

    isolated deinit { cancel() }

    func cancel() {
        selection?.cancel()
        selection = nil
        area?.cancelOperation(nil)
        area = nil
        task?.cancel()
        task = nil
    }

    func select(in session: DeveloperToolsSession) {
        guard !session.isClosed, let web = session.web else { return }
        cancel()
        let layer = DeveloperAreaCapture.begin(on: web)
        area = layer
        // Give WebKit a turn to remove the overlay before taking a picture.
        selection = layer.selections.receive(on: DispatchQueue.main).sink(
            receiveCompletion: { [weak self, weak layer] _ in
                guard let self, self.area === layer else { return }
                self.area = nil
                self.selection = nil
            },
            receiveValue: { [weak self, weak layer, weak session, weak web] rect in
                guard let self, let layer, self.area === layer, let session, session.web === web else { return }
                self.capture(.area(rect), in: session)
            })
    }

    enum Subject {
        case viewport, page, area(CGRect)
    }

    func capture(_ subject: Subject, in session: DeveloperToolsSession) {
        guard !session.isClosed, let web = session.web else { return }
        cancel()
        let host = session.isPrivate ? nil : web.url?.host()
        task = Task { [weak web, weak session, renderer] in
            do {
                guard let web, !Task.isCancelled else { return }
                let source = try await Self.source(subject, web: web)
                let png = try await renderer.png(source)
                guard !Task.isCancelled, session?.web === web, session?.isClosed == false else { return }
                await DeveloperScreenshot.save(png, host: host)
            } catch {
                guard !Task.isCancelled, session?.isClosed == false else { return }
                session?.message = "Couldn't capture this page"
            }
        }
    }

    private static func source(_ subject: Subject, web: WKWebView) async throws -> PageRaster.Source {
        let config: WKSnapshotConfiguration?
        switch subject {
        case .viewport: config = nil
        case .area(let rect):
            config = WKSnapshotConfiguration()
            config?.rect = rect
        case .page:
            let scale = web.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            return .pdf(try await web.pdf(), backing: scale)
        }
        let image = try await web.takeSnapshot(configuration: config)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw PageRaster.Failure.image
        }
        return .snapshot(cg, size: image.size, cropped: false)
    }
}

extension DeveloperToolsSession {
    func captureScreenshot() { captures.capture(.viewport, in: self) }
    func captureFullSizeScreenshot() { captures.capture(.page, in: self) }
    func captureAreaScreenshot() { captures.select(in: self) }

    func captureNodeScreenshot() {
        guard let node = selectedNode else {
            message = "Pick a node in the Elements panel first"
            return
        }
        captureScreenshot(node)
    }
}
