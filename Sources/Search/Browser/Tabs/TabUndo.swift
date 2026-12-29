import Combine
import Foundation

/// ⌘Z can undo one tab action across all windows of the application. A
/// command in another window supersedes it. Application registries and
/// windows being restored in tests never share an undo slot.
@MainActor
final class TabUndo {
    private struct Close {
        weak var browser: Browser?
        let ghost: Browser.Ghost.ID
        var active: Tab.ID?
        var row: [Tab.ID]?
    }

    private enum Action {
        case close(Close)
        case move(Browser.MoveUndo)
    }

    private var action: Action?
    private var settlement: AnyCancellable?
    private var moving = false

    func clear() {
        settlement = nil
        action = nil
    }

    /// The close may be one of a batch. Capture the final selection and
    /// order next turn, only if the same close still owns the slot.
    func closed(_ ghost: Browser.Ghost.ID, in browser: Browser) {
        clear()
        action = .close(Close(browser: browser, ghost: ghost))
        settlement = Just(ghost).receive(on: DispatchQueue.main).sink { [weak self, weak browser] id in
            guard let self, let browser, case .close(var value) = action,
                  value.browser === browser, value.ghost == id else { return }
            value.active = browser.activeID
            value.row = browser.tabs.map(\.id)
            action = .close(value)
            settlement = nil
        }
    }

    func canReopen(in browser: Browser) -> Bool {
        guard case .close(let last) = action, last.browser === browser,
              let ghost = browser.ghosts.last, last.ghost == ghost.id,
              (browser.windows.lastClosedAt ?? .distantPast) <= ghost.at else { return false }
        guard let row = last.row else { return true }
        return last.active == browser.activeID && row.elementsEqual(browser.tabs.lazy.map(\.id))
    }

    func forgetExpiredClose(in browser: Browser) {
        guard case .close(let last) = action, last.browser === browser,
              !browser.ghosts.contains(where: { $0.id == last.ghost }) else { return }
        clear()
    }

    func move(in browser: Browser, kind: Browser.MoveUndo.Kind, change: () -> Void) {
        guard !moving else { return change() }
        moving = true
        defer { moving = false }
        guard let move = browser.captureMove(kind, change) else { return }
        clear()
        action = .move(move)
    }

    func moveToUndo(in browser: Browser) -> Browser.MoveUndo? {
        guard case .move(let last) = action, last.browser === browser,
              last.space == browser.spaceID, last.scene == browser.moveScene else { return nil }
        return last
    }
}
