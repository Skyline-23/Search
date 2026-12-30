/// The card sends the same commands to each player. A track player
/// changes songs, a web player seeks in the current timeline.
public enum PlaybackCommand: Equatable, Sendable {
    case open, close, toggle, previous, next
    case seek(Double)
    case volume(Double)
}

public enum PlaybackControls: Sendable {
    case web, tracks

    public func canClose(paused: Bool) -> Bool { self == .tracks || paused }

    public func skip(forward: Bool, in time: MediaTimeline?) -> PlaybackCommand? {
        if self == .tracks { return forward ? .next : .previous }
        guard let time else { return nil }
        return PlaybackScale.time(time).step(from: time.position, forward: forward)
    }
}

/// Position is in seconds. Volume is a unit fraction. Keep pointer and
/// accessibility adjustments within the same bounds.
public enum PlaybackScale: Sendable {
    case time(MediaTimeline)
    case volume

    public var live: Bool {
        if case .volume = self { return true }
        return false
    }

    public func value(at fraction: Double) -> Double {
        switch self {
        case .time(let time): time.target(fraction)
        case .volume: min(1, max(0, fraction))
        }
    }

    public func command(at fraction: Double) -> PlaybackCommand {
        switch self {
        case .time: .seek(value(at: fraction))
        case .volume: .volume(value(at: fraction))
        }
    }

    public func step(from value: Double, forward: Bool) -> PlaybackCommand {
        switch self {
        case .time(let time):
            .seek(min(time.duration, max(0, value + (forward ? 10 : -10))))
        case .volume:
            .volume(min(1, max(0, value + (forward ? 0.05 : -0.05))))
        }
    }
}
