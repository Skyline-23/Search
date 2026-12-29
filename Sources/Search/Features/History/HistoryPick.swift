import AppKit
import Combine
import HistorySearch

@MainActor
final class HistoryPick: ObservableObject {
    @Published var selection = HistorySelection()

    enum Command { case selectAll, remove, cancel }

    func command(_ input: WindowInput.Event, in window: NSWindow?, searchFocused: Bool) -> Command? {
        let event = input.value
        guard !input.consumed, let window, event.window === window, event.type == .keyDown,
              !searchFocused, !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField)
        else { return nil }
        let keys = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if keys == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
            return .selectAll
        }
        guard keys.isEmpty, !selection.keys.isEmpty else { return nil }
        switch event.keyCode {
        case 53: return .cancel
        case 51, 117: return .remove
        default: return nil
        }
    }
}
