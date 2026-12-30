import Combine
import WebKit

/// What the user is moving determines the wording and whether to read
/// one page directly or gather all answers before asking once.
enum SpaceMove {
    case tab, group, folder, selection

    var title: String {
        switch self {
        case .tab: "Move Tab?"
        case .group: "Move Group?"
        case .folder: "Move Folder?"
        case .selection: "Move Tabs?"
        }
    }

    func detail(_ name: String) -> String {
        switch self {
        case .tab: "This page has unsaved form entries. It will reopen in “\(name)” with that Space’s sign-ins, so the entries may be lost."
        case .group: "A page in this group has unsaved form entries. The group will reopen in “\(name)” with that Space’s sign-ins, so the entries may be lost."
        case .folder: "A page in this folder has unsaved form entries. The folder will reopen in “\(name)” with that Space’s sign-ins, so the entries may be lost."
        case .selection: "A page among these tabs has unsaved form entries. They will reopen in “\(name)” with that Space’s sign-ins, so the entries may be lost."
        }
    }
}

extension Browser {
    /// Read only the pages that would change sign-ins. A document can
    /// navigate and a space can disappear while WebKit or a sheet answers.
    /// Validate both before asking and again before touching the selection,
    /// the pinned tree, or the two session records.
    func reviewedSpaceMove(_ kind: SpaceMove, _ pages: [Tab], from source: UUID, to target: Space)
        -> AnyPublisher<Space, Never> {
        guard !pages.isEmpty else { return Just(target).eraseToAnyPublisher() }
        let store = directory.store(for: target.id)
        let checking = pages.filter { !$0.shy && $0.store !== store }
        guard let first = checking.first else { return Just(target).eraseToAnyPublisher() }

        let here = source == spaceID
        let originals = Set(pages.map(MovingPage.init))
        let pending = kind == .tab
            ? first.unsaved().eraseToAnyPublisher()
            : PageDrafts.any(in: checking).receive(on: DispatchQueue.main).eraseToAnyPublisher()

        func destination(in browser: Browser) -> Space? {
            guard browser.prefs.usesSpaces, !browser.privateWindow, (browser.spaceID == source) == here,
                  let space = browser.spaces.first(where: { $0.id == target.id }),
                  browser.directory.store(for: target.id) === store else { return nil }
            let row = here ? browser.tabs : browser.parked[source]?.tabs ?? []
            var remaining = originals
            for tab in row where remaining.remove(MovingPage(tab)) != nil {
                if remaining.isEmpty { return space }
            }
            return nil
        }

        return pending.flatMap { [weak self] dirty -> AnyPublisher<Bool, Never> in
            guard dirty else { return Just(true).eraseToAnyPublisher() }
            guard let self, let space = destination(in: self) else { return Just(false).eraseToAnyPublisher() }
            return self.windows.questions.confirmation(kind.title, detail: kind.detail(space.name), confirm: "Move")
                .eraseToAnyPublisher()
        }.compactMap { [weak self] approved -> Space? in
            guard approved, let self else { return nil }
            return destination(in: self)
        }.eraseToAnyPublisher()
    }
}

private struct MovingPage: Hashable {
    let id: Tab.ID
    let document: UInt64
    let group: UUID?
    let folder: UUID?

    @MainActor init(_ tab: Tab) {
        id = tab.id
        document = tab.documentGeneration
        group = tab.groupID
        folder = tab.pinFolder
    }
}
