import AppKit
import Combine
import QuartzCore

/// The display and run loop observed for one hidden-window measurement.
/// The caller owns one cancellation for the link and both observers, even
/// if an event has no target or the client stops listening.
@MainActor
final class DisplaySampling: NSObject {
    private var woke: CFAbsoluteTime = 0
    private(set) var passes: [Double] = []
    private let frames = PassthroughSubject<CFTimeInterval, Never>()
    var timestamps: AnyPublisher<CFTimeInterval, Never> { frames.eraseToAnyPublisher() }

    @objc private func tick(_ link: CADisplayLink) {
        frames.send(link.timestamp)
    }

    func start(on screen: NSScreen, minimum: Swift.Float? = nil, after delay: TimeInterval = 0) -> AnyCancellable {
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.woke = CFAbsoluteTimeGetCurrent() }
        }
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.finishPass() }
        }
        let observers = [wake, sleep].compactMap { $0 }
        for observer in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        if let minimum {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: minimum, maximum: 120, preferred: 120)
        }
        let pending: AnyCancellable?
        if delay > 0 {
            pending = Just(()).delay(for: .seconds(delay), scheduler: DispatchQueue.main)
                .sink { link.add(to: .main, forMode: .common) }
        } else {
            pending = nil
            link.add(to: .main, forMode: .common)
        }
        return AnyCancellable {
            pending?.cancel()
            link.invalidate()
            for observer in observers { CFRunLoopObserverInvalidate(observer) }
        }
    }

    private func finishPass() {
        guard woke > 0 else { return }
        passes.append((CFAbsoluteTimeGetCurrent() - woke) * 1000)
        woke = 0
    }
}
