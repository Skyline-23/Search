import Combine
import PageRendering
import WebKit

/// Rendering and file naming are serialized per application. The current
/// choice, overlay and hidden run's last answer belong to one window.
@MainActor
final class PageCaptures {
    private let clipboard: any ClipboardSource
    private let probeFolder: URL?
    private lazy var renderer = CaptureRenderer()

    init(clipboard: any ClipboardSource, probeFolder: URL?) {
        self.clipboard = clipboard
        self.probeFolder = probeFolder
    }

    func makeSession() -> CaptureSession {
        CaptureSession(clipboard: clipboard, renderer: renderer, probe: probeFolder.map(CaptureProbe.init))
    }
}

@MainActor
final class CaptureProbe {
    let folder: URL
    let board = NSPasteboard.withUniqueName()
    var last: (kind: SnapGeometry.Choice.Kind, outcome: CaptureSession.Outcome)?

    init(folder: URL) { self.folder = folder }

    isolated deinit { board.releaseGlobally() }
}

@MainActor
final class CaptureSession {
    private let clipboard: any ClipboardSource
    private let renderer: CaptureRenderer
    let probe: CaptureProbe?
    private weak var tab: Tab?
    var selection: AnyCancellable?
    var requests: [UUID: Task<Void, Never>] = [:]

    init(clipboard: any ClipboardSource, renderer: CaptureRenderer, probe: CaptureProbe?) {
        self.clipboard = clipboard
        self.renderer = renderer
        self.probe = probe
    }

    func choices(in tab: Tab) -> AnyPublisher<SnapGeometry.Choice?, Never> {
        self.tab = tab
        return tab.web.callResult(SnapGeometry.script + """

        return await new Promise(function (answer) { window.__officeCapture.on(answer, accent); });
        """, arguments: ["accent": SnapGeometry.accent]).map(SnapGeometry.Choice.init).eraseToAnyPublisher()
    }

    func finishSelection() {
        selection = nil
        tab = nil
    }

    func close() {
        cancel()
        for task in requests.values { task.cancel() }
        requests.removeAll()
    }

    func cancel() {
        selection = nil
        tab?.built?.evaluateInSearch("window.__officeCapture && window.__officeCapture.off()")
        tab = nil
    }

    /// The NSImage WebKit returns stays on the main actor. Only the
    /// immutable CGImage goes to the encoder.
    private func source(_ choice: SnapGeometry.Choice, plan: SnapGeometry.Plan, web: WKWebView,
                        backing: CGFloat) async throws -> CaptureRenderer.Source {
        if choice.kind == .page {
            return .pdf(try await web.pdf(), backing: backing)
        }
        let config = WKSnapshotConfiguration()
        config.rect = plan.rect
        config.afterScreenUpdates = true
        if let width = plan.width { config.snapshotWidth = NSNumber(value: Double(width)) }
        let image = try await web.takeSnapshot(configuration: config)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw CaptureRenderer.Failure.image
        }
        return .snapshot(cg, size: image.size, cropped: plan.cropped)
    }

    enum Outcome {
        case copied(Receipt, rect: CGRect)
        case failure(String)
    }

    struct Receipt {
        let size: CGSize
        let width: Int
        let height: Int
        let cropped: Bool
        let file: URL?
    }

    func take(_ choice: SnapGeometry.Choice, plan: SnapGeometry.Plan, web: WKWebView, backing: CGFloat,
              passing: Bool, destination: CaptureRenderer.Destination) async throws -> Receipt {
        let input = try await source(choice, plan: plan, web: web, backing: backing)
        let image = try await renderer.render(input)
        try Task.checkCancellation()
        SnapGeometry.copy(png: image.png, tiff: image.tiff, passing: passing, to: probe?.board ?? clipboard.board)
        let file = try? await renderer.save(image.png, to: destination)
        try Task.checkCancellation()
        return Receipt(size: image.size, width: image.width, height: image.height, cropped: image.cropped, file: file)
    }
}
