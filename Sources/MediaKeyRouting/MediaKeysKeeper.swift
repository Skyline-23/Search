import Combine
import Foundation

/// Delivers an expiry on the main run loop. Each call represents a new
/// interval and cancellation must stop the underlying clock.
@MainActor
public protocol MediaKeyClock {
    func deadline() -> AnyPublisher<Void, Never>
}

public struct MediaKeyTimer: MediaKeyClock {
    public init() {}

    public func deadline() -> AnyPublisher<Void, Never> {
        Timer.publish(every: 10, on: .main, in: .default)
            .autoconnect()
            .map { _ in () }
            .eraseToAnyPublisher()
    }
}

/// What hands the media keys back: a tab.
@MainActor
public protocol HandsKeysBack: AnyObject {
    func handBack()
}

/// Which quiet tab keeps the media keys while Search is in front: the one
/// paused last, once its ten seconds are up, until Search goes to the
/// background for ten seconds or another tab is paused.
@MainActor
public final class MediaKeysKeeper {
    private var active = false
    private var keepsInBackground = false
    private var observations: Set<AnyCancellable> = []

    /// The tab paused last.
    private weak var last: HandsKeysBack?
    /// Its ten seconds ran out with Search in front: it kept the keys.
    public private(set) var keeping = false
    private var grace: AnyCancellable?
    private let clock: any MediaKeyClock

    public init(activity: AnyPublisher<Bool, Never>, preference: AnyPublisher<Bool, Never>, clock: any MediaKeyClock) {
        self.clock = clock
        preference.removeDuplicates().sink { [weak self] keep in
            guard let self else { return }
            keepsInBackground = keep
            if !keep { settingChanged() }
        }.store(in: &observations)
        activity.removeDuplicates().sink { [weak self] inFront in
            guard let self else { return }
            active = inFront
            if inFront { grace = nil } else { resigned() }
        }.store(in: &observations)
    }

    /// The tab's silence and the application's absence have separate
    /// deadlines. A new subscription always starts a fresh interval.
    public func afterSilence() -> AnyPublisher<Void, Never> {
        clock.deadline().first().eraseToAnyPublisher()
    }

    // The tab's quiet timer may have fired already, or may fire during
    // this interval. Only release once both timers have elapsed.
    private func resigned() {
        grace = nil
        guard last != nil, !keepsInBackground else { return }
        grace = afterSilence().sink { [weak self] in
            self?.grace = nil
            self?.releaseIfBackgrounded()
        }
    }

    /// A tab's sound stopped. The tab that kept the keys before, if
    /// another, is handed back to give them up now.
    public func paused(_ tab: HandsKeysBack) -> HandsKeysBack? {
        grace = nil
        let before = keeping && last !== tab ? last : nil
        last = tab
        keeping = false
        return before
    }

    /// A tab's sound started again: whatever it kept, it plays now.
    public func played(_ tab: HandsKeysBack) {
        if last === tab {
            grace = nil
            last = nil
            keeping = false
        }
    }

    /// A tab's ten seconds ran out: true to hand the keys back now, false
    /// when it is the one paused last and Search is in front, or when keeping
    /// the media keys on a paused tab is turned on (#1989).
    public func handsBack(_ tab: HandsKeysBack) -> Bool {
        guard last === tab else { return true }
        guard active || grace != nil || keepsInBackground else {
            last = nil
            return true
        }
        keeping = true
        return false
    }

    /// After the background grace period: the tab that kept the keys, if any.
    /// Left alone while keeping media keys on a paused tab is turned on.
    func left() -> HandsKeysBack? {
        guard !keepsInBackground else { return nil }
        guard keeping else { return nil }
        defer {
            keeping = false
            last = nil
        }
        return last
    }

    /// Called when Settings › Keyboard & Mouse › Advanced › Mouse and key
    /// habits › Keep media keys on a paused tab changes: if turned off while
    /// Search is in the background, hand back any tab that was kept.
    private func settingChanged() {
        grace = nil
        releaseIfBackgrounded()
    }

    private func releaseIfBackgrounded() {
        guard !active else { return }
        left()?.handBack()
    }
}
