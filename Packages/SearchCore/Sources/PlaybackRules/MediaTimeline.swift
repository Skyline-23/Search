import Foundation

public struct MediaTimeline: Equatable, Sendable {
    public private(set) var position: Double
    public let duration: Double

    public init?(_ position: Double, _ duration: Double) {
        guard position.isFinite, duration.isFinite, duration > 0, duration < 1e10 else { return nil }
        self.duration = duration
        self.position = min(duration, max(0, position))
    }

    public mutating func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        position = min(duration, max(0, seconds))
    }

    public func target(_ fraction: Double) -> Double { min(1, max(0, fraction)) * duration }

    public static func clock(_ time: Double) -> String {
        // Media time originates in the page or a system player.
        guard time.isFinite, time >= 0, time < Double(Int.max) else { return "0:00" }
        let seconds = Int(time)
        let minutes = seconds / 60
        return minutes < 60 ? String(format: "%d:%02d", minutes, seconds % 60)
            : String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds % 60)
    }
}
