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

    enum Kind { case move, split, resize }

    struct Move {
        weak var browser: Browser?
        let kind: Kind
        let before: TabArrangement
        let after: TabArrangement
    }

    private enum Action {
        case close(Close)
        case move(Move)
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

    func move(in browser: Browser, kind: Kind, change: () -> Void) {
        guard !moving else { return change() }
        moving = true
        defer { moving = false }
        let before = TabArrangement(browser)
        change()
        guard !before.matches(browser) else { return }
        clear()
        action = .move(Move(browser: browser, kind: kind, before: before, after: TabArrangement(browser)))
    }

    func moveToUndo(in browser: Browser) -> Move? {
        guard case .move(let last) = action, last.browser === browser,
              last.before.space == browser.spaceID, last.after.matches(browser) else { return nil }
        return last
    }
}
