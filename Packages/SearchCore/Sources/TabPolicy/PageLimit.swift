import Foundation

/// A process can host several tabs. Count its footprint once and keep
/// the whole process awake when any of its pages still needs it.
public enum PageLimit: String, CaseIterable, Identifiable, Sendable {
    case off, quarter, half

    public var id: String { rawValue }

    public func bytes(of memory: UInt64) -> UInt64? {
        switch self {
        case .off: nil
        case .quarter: memory / 4
        case .half: memory / 2
        }
    }

    public struct Page: Sendable {
        public let pid: pid_t
        public let bytes: UInt64
        public let touched: Date
        public let kept: Bool

        public init(pid: pid_t, bytes: UInt64, touched: Date, kept: Bool) {
            self.pid = pid
            self.bytes = bytes
            self.touched = touched
            self.kept = kept
        }
    }

    public static let recent: TimeInterval = 5 * 60

    private struct Process {
        var lastUse: Date
        var kept: Bool
    }

    /// Compare distinct footprints without ever overflowing their sum.
    public static func exceeds<S: Sequence>(_ footprints: S, limit: UInt64) -> Bool where S.Element == UInt64 {
        var remaining = limit
        for size in footprints {
            guard size <= remaining else { return true }
            remaining -= size
        }
        return false
    }

    /// Prefer the least recently used eligible process. A tie always
    /// resolves to the lower process ID, regardless of dictionary order.
    public static func next(_ pages: [Page], over limit: UInt64, tried: Set<pid_t> = [],
                            now: Date = Date()) -> pid_t? {
        var processes: [pid_t: Process] = [:]
        var remaining = limit
        var over = false
        for page in pages {
            if var process = processes[page.pid] {
                process.lastUse = max(process.lastUse, page.touched)
                process.kept = process.kept || page.kept
                processes[page.pid] = process
            } else {
                if page.bytes > remaining { over = true }
                else { remaining -= page.bytes }
                processes[page.pid] = Process(lastUse: page.touched, kept: page.kept)
            }
        }
        guard over else { return nil }
        var earliest: (Date, pid_t)?
        for (id, process) in processes where !process.kept && !tried.contains(id) {
            guard now.timeIntervalSince(process.lastUse) >= recent else { continue }
            let candidate = (process.lastUse, id)
            if let earliest, earliest <= candidate { continue }
            earliest = candidate
        }
        return earliest?.1
    }
}
