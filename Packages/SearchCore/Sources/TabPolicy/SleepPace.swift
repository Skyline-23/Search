import Foundation

/// A Mac under thermal pressure alone keeps the selected pace. Only
/// Low Power Mode, when opted in, caps the wait at the shortest pace.
public enum SleepPace: String, CaseIterable, Identifiable, Sendable {
    case later, normal, sooner

    public var id: String { rawValue }

    public var wait: TimeInterval {
        switch self {
        case .later: return 2 * 60 * 60
        case .normal: return 30 * 60
        case .sooner: return 10 * 60
        }
    }

    public func wait(lowPower: Bool, savesPower: Bool, override: TimeInterval = 0) -> TimeInterval {
        if override > 0 { return override }
        return lowPower && savesPower ? min(wait, Self.sooner.wait) : wait
    }
}
