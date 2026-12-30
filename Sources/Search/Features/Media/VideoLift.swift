import Combine
import WebKit

/// The two snapshots and the page script must be requested in this order,
/// before waiting for any reply. The page process handles them in order,
/// but their replies can arrive in a different order.
@MainActor
final class VideoLift {
    struct Source {
        let details: [String: Any]
        let frame: WKFrameInfo?

        init?(_ value: Any?, in frame: WKFrameInfo? = nil) {
            guard let details = value as? [String: Any], details["floating"] as? Bool == true else { return nil }
            self.details = details
            self.frame = frame
        }
    }

    struct Capture {
        let page: NSImage?
        let isolated: NSImage?
        let source: Source?
    }

    private let handoff: VideoHandoff
    private let quietly: Bool
    private let request = UUID()
    private var child: WKFrameInfo?
    private var page: PageView { handoff.page }

    init(handoff: VideoHandoff, quietly: Bool) {
        self.handoff = handoff
        self.quietly = quietly
    }

    /// Cancelling a subscriber cannot recall a script already sent to
    /// WebKit. Stamp only successful isolations in Search's isolated world.
    /// A newer lift or a replacement document must never be undone.
    private func isolate(in frame: WKFrameInfo? = nil, host: String? = nil) -> Future<Any?, Never> {
        let filter = quietly && host == nil ? Isolate.real : ""
        let script = host.map(Isolate.frameOn) ?? Isolate.on
        return page.evaluation("""
        (function () {
          \(filter)
          const result = \(script)
          if (result && result.floating) window.__officeFloatHome.request = '\(request.uuidString)';
          return result;
        })()
        """, in: frame)
    }

    private func restore(in frame: WKFrameInfo?) {
        guard handoff.pendingOnPage else { return }
        page.evaluateInSearch("""
        if (window.__officeFloatHome?.request === '\(request.uuidString)') {
          \(Isolate.off)
        }
        """, in: frame)
    }

    func cancel() {
        if let child { restore(in: child) }
        restore(in: nil)
        handoff.cancel()
    }

    func capture(_ picture: WKSnapshotConfiguration) -> AnyPublisher<Capture, Never> {
        let before = snapshot(picture)
        let selection = isolate()
        // The second picture omits controls, captions and other overlays
        // that would flash in a crop of the original page (#543).
        let after = snapshot(picture)
        return Publishers.Zip3(before, selection, after)
            .receive(on: DispatchQueue.main)
            .flatMap { [self] shot, value, alone -> AnyPublisher<Capture, Never> in
                let source = Source(value)
                guard source == nil, let tab = handoff.current, !tab.mediaFrames.isEmpty else {
                    return Just(Capture(page: shot, isolated: alone, source: source)).eraseToAnyPublisher()
                }
                return ranked(Array(tab.mediaFrames.reversed()))
                    .flatMap { [self] in select(in: $0) }
                    .map { Capture(page: shot, isolated: nil, source: $0) }
                    .eraseToAnyPublisher()
            }
            .eraseToAnyPublisher()
    }

    private func snapshot(_ picture: WKSnapshotConfiguration) -> Future<NSImage?, Never> {
        Future { resolve in
            self.page.takeSnapshot(with: picture) { image, _ in resolve(.success(image)) }
        }
    }

    /// Check all independent frame sizes at once (#851). When two areas
    /// match, keep the original recency order regardless of reply timing.
    private func ranked(_ frames: [WKFrameInfo]) -> AnyPublisher<[WKFrameInfo], Never> {
        guard frames.count > 1 else { return Just(frames).eraseToAnyPublisher() }
        let probe = Isolate.videoArea(quietly: quietly)
        let checks = frames.enumerated().map { index, frame in
            self.page.evaluation(probe, in: frame).map { result in
                (index: index, area: (result as? NSNumber)?.doubleValue ?? 0)
            }
        }
        return Publishers.MergeMany(checks).collect().map { answers in
            answers.sorted { a, b in
                a.area == b.area ? a.index < b.index : a.area > b.area
            }.map { frames[$0.index] }
        }.eraseToAnyPublisher()
    }

    /// Only one frame may change the page at a time. Undo a child frame
    /// whose host disappeared before trying the next one.
    private func select(in frames: [WKFrameInfo]) -> AnyPublisher<Source?, Never> {
        frames.publisher
            .flatMap(maxPublishers: .max(1)) { [self] in isolateFrame($0) }
            .compactMap { $0 }
            .first()
            .map(Optional.some)
            .replaceEmpty(with: nil)
            .eraseToAnyPublisher()
    }

    private func isolateFrame(_ frame: WKFrameInfo) -> AnyPublisher<Source?, Never> {
        guard handoff.current != nil else { return Just(nil).eraseToAnyPublisher() }
        child = frame
        return isolate(in: frame)
            .flatMap { [self] answer -> AnyPublisher<Source?, Never> in
                guard Source(answer) != nil, handoff.current != nil else { return Just(nil).eraseToAnyPublisher() }
                let frameURL = frame.request.url?.absoluteString ?? ""
                return isolate(host: frameURL).map { [self] result in
                    let selected = Source(result, in: frame)
                    if selected == nil { restore(in: frame) }
                    return selected
                }.eraseToAnyPublisher()
            }
            .eraseToAnyPublisher()
    }
}
