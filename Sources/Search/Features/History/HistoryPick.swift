import AppKit
import Combine
import HistorySearch

@MainActor
final class HistoryPick: ObservableObject {
    @Published var selection = HistorySelection()

    static func searchFieldFocused(in window: NSWindow?) -> Bool {
        guard let view = window?.firstResponder as? NSView else { return false }
        return view is NSTextView || view is NSTextField
    }
}

@MainActor
enum HistoryPickKeys {
    struct Handlers {
        /// The list is showing, not Clear…'s choices.
        var active: () -> Bool = { false }
        /// The window it shows in: keys pressed in another are that one's.
        var window: () -> NSWindow? = { nil }
        /// Something is picked: Delete and Escape are the list's only then.
        var picked: () -> Bool = { false }
        var searchFocused: () -> Bool = { false }
        var selectAll: () -> Void = {}
        var remove: () -> Void = {}
        var cancel: () -> Void = {}
    }

    private static var depth = 0
    private static var monitor: Any?
    static var handlers = Handlers()

    static func began() {
        depth += 1
        guard depth == 1, monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard handlers.active(), let window = handlers.window(), event.window === window else { return event }
            if handlers.searchFocused() || HistoryPick.searchFieldFocused(in: event.window) { return event }
            let keys = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if keys == .command,
               event.charactersIgnoringModifiers?.lowercased() == "a" {
                handlers.selectAll()
                return nil
            }
            guard keys.isEmpty, handlers.picked() else { return event }
            if event.keyCode == 53 {
                handlers.cancel()
                return nil
            }
            if event.keyCode == 51 || event.keyCode == 117 {
                handlers.remove()
                return nil
            }
            return event
        }
    }

    static func ended() {
        depth = max(0, depth - 1)
        guard depth == 0, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        handlers = Handlers()
    }
}
