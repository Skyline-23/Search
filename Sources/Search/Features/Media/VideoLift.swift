import Combine
import WebKit

/// The two snapshots and the page script must be requested in this order,
/// before waiting for any reply. The page process handles them in order,
/// but their replies can arrive in a different order.
@MainActor
struct VideoLift {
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

    let handoff: VideoHandoff
    let quietly: Bool
    private var page: PageView { handoff.page }
    private var isolate: String { quietly ? Isolate.quietly : Isolate.on }

    func capture(_ picture: WKSnapshotConfiguration) -> AnyPublisher<Capture, Never> {
        let before = snapshot(picture)
        let selection = page.evaluation(isolate)
        let after = snapshot(picture)
        return Publishers.Zip3(before, selection, after)
            .flatMap { shot, value, alone -> AnyPublisher<Capture, Never> in
                let source = Source(value)
                guard source == nil, let tab = handoff.current, !tab.mediaFrames.isEmpty else {
                    return Just(Capture(page: shot, isolated: alone, source: source)).eraseToAnyPublisher()
                }
                return ranked(Array(tab.mediaFrames.reversed()))
                    .flatMap { select(in: $0) }
                    .map { Capture(page: shot, isolated: nil, source: $0) }
                    .eraseToAnyPublisher()
            }
            .eraseToAnyPublisher()
    }

    private func snapshot(_ picture: WKSnapshotConfiguration) -> Future<NSImage?, Never> {
        Future { resolve in
            page.takeSnapshot(with: picture) { image, _ in resolve(.success(image)) }
        }
    }

    /// Check all independent frame sizes at once (#851). When two areas
    /// match, keep the original recency order regardless of reply timing.
    private func ranked(_ frames: [WKFrameInfo]) -> AnyPublisher<[WKFrameInfo], Never> {
        guard frames.count > 1 else { return Just(frames).eraseToAnyPublisher() }
        let probe = Isolate.videoArea(quietly: quietly)
        let checks = frames.enumerated().map { index, frame in
            page.evaluation(probe, in: frame).map { result in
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
            .flatMap(maxPublishers: .max(1)) { isolateFrame($0) }
            .compactMap { $0 }
            .first()
            .map(Optional.some)
            .replaceEmpty(with: nil)
            .eraseToAnyPublisher()
    }

    private func isolateFrame(_ frame: WKFrameInfo) -> AnyPublisher<Source?, Never> {
        guard handoff.current != nil else { return Just(nil).eraseToAnyPublisher() }
        return page.evaluation(isolate, in: frame)
            .flatMap { answer -> AnyPublisher<Source?, Never> in
                guard Source(answer) != nil, handoff.current != nil else { return Just(nil).eraseToAnyPublisher() }
                let frameURL = frame.request.url?.absoluteString ?? ""
                return page.evaluation(Isolate.frameOn(url: frameURL)).map { result in
                    let selected = Source(result, in: frame)
                    if selected == nil { page.evaluateInSearch(Isolate.off, in: frame) }
                    return selected
                }.eraseToAnyPublisher()
            }
            .eraseToAnyPublisher()
    }
}
