import Combine
import Foundation

@MainActor
package protocol ExtensionGroups: AnyObject {
    func visibleGroups() -> Set<GroupWatch.Shape>
}

/// Says "changed" to every listening context when the groups an extension is
/// shown are not what they were.
@MainActor
package final class GroupWatch {
    /// A group as an extension sees it change: its title and whether it is
    /// folded, which is all the shim tells (see `shape` there).
    package struct Shape: Hashable, Sendable {
        let id: UUID
        let name: String
        let collapsed: Bool

        package init(id: UUID, name: String, collapsed: Bool) {
            self.id = id
            self.name = name
            self.collapsed = collapsed
        }
    }

    private weak var source: (any ExtensionGroups)?
    private let turn: AnyPublisher<Void, Never>
    private var ears: [ExtensionEar] = []
    private var last: Set<Shape> = []
    private var settling: AnyCancellable?

    package init(source: any ExtensionGroups, turn: AnyPublisher<Void, Never>) {
        self.source = source
        self.turn = turn
    }

    var isListened: Bool { !ears.isEmpty }

    func add(_ ear: ExtensionEar) {
        ears.removeAll { $0.port.isDisconnected }
        guard !ears.contains(where: { $0 === ear }) else { return }
        if ears.isEmpty { last = source?.visibleGroups() ?? [] }
        ears.append(ear)
    }

    func remove(_ ear: ExtensionEar) {
        ears.removeAll { $0 === ear }
    }

    /// Called wherever a group, or a tab's place in one, may have changed.
    /// Cheap where nobody listens, which is nearly always. Looked at once
    /// the change has been made: the publishers it comes from speak before
    /// it is, and several changes at once (a group closed with its tabs) are
    /// one look.
    package func changed() {
        guard !ears.isEmpty, settling == nil else { return }
        settling = turn.prefix(1).sink { [weak self] in self?.settle() }
    }

    private func settle() {
        settling = nil
        ears.removeAll { $0.port.isDisconnected }
        guard !ears.isEmpty, let now = source?.visibleGroups() else { return }
        guard now != last else { return }
        last = now
        for ear in ears { ear.say(["changed": true]) }
    }
}
