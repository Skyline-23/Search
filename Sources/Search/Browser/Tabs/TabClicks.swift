import AppKit
import Combine

/// A press can select a tab and rebuild its view before the tap arrives.
/// Remember the event across that redraw, for this set of windows only.
@MainActor
final class TabClicks {
    private static let fresh: TimeInterval = 0.5
    private var last: (flags: NSEvent.ModifierFlags, at: TimeInterval)?
    private var down: (count: Int, at: TimeInterval)?
    private var claimed: TimeInterval?
    private var released: TimeInterval?
    private let useSystemEvents: Bool
    private let releases = PassthroughSubject<Void, Never>()
    private var observation: AnyCancellable?

    init(input: WindowInput?) {
        if case .application = input { useSystemEvents = true } else { useSystemEvents = false }
        observation = input?.publisher(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged])
            .sink { [weak self] in self?.receive($0.value) }
    }

    private func receive(_ event: NSEvent) {
        last = (event.modifierFlags, event.timestamp)
        switch event.type {
        case .leftMouseDown:
            down = (event.clickCount, event.timestamp)
            newPress()
        case .leftMouseUp:
            releases.send()
        default:
            break
        }
    }

    /// Give the tab's release handler time to see which press selected it.
    var nextRelease: AnyPublisher<Void, Never> {
        releases.prefix(1).receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    /// A tap can finish after AppKit has let go of its current event.
    var flags: NSEvent.ModifierFlags {
        if let last, ProcessInfo.processInfo.systemUptime - last.at < Self.fresh { return last.flags }
        return useSystemEvents ? NSEvent.modifierFlags : []
    }

    var count: Int {
        if let down, ProcessInfo.processInfo.systemUptime - down.at < Self.fresh { return down.count }
        return 1
    }

    /// A cross takes a press before the tab's gestures can select it (#1783).
    /// Keep the claim through the tap even if closing removes the cross.
    var heldByCross: Bool { holds(useSystemEvents ? NSApp.currentEvent : nil) }

    func holds(_ event: NSEvent?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let claimed else { return false }
        if let event, event.type == .leftMouseDown { return event.timestamp == claimed }
        guard let released else { return true }
        return now - released < 0.3
    }

    func newPress() {
        claimed = nil
        released = nil
    }

    func claim(_ event: NSEvent) {
        claimed = event.timestamp
        released = nil
    }

    func release(_ event: NSEvent) { released = event.timestamp }
}
