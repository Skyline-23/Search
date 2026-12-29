import AppKit
import Combine

/// A tab or pin carried by hand (Carried, PinCarried) that never hears the
/// drag end (#846). SwiftUI calls a drag off, without a word to onEnded,
/// when what is drawn in the carried view changes under the hand: a square
/// whose page starts loading as the press that picks it up selects it (the
/// ring in place of its icon, a second or so in), or whose icon arrives.
/// The square kept its held state and stayed floating mid-drag, shadowed,
/// the block it was over still showing where it would land. Each carry now
/// ends twice over: when SwiftUI puts its @GestureState back, which it does
/// on a call-off too, and, should even that not come, at the next press of
/// the button anywhere in Search, which can't go down again before the
/// carry it was holding is over. A row is carried the same way and guarded
/// the same way.
@MainActor
final class CarryGuard {
    enum Reason { case escape, nextPress }

    private struct Ticket {
        let escapes: Bool
        let end = PassthroughSubject<Reason, Never>()
    }

    private let input: WindowInput?
    private var monitor: AnyCancellable?
    private var active: [UUID: Ticket] = [:]

    init(input: WindowInput?) { self.input = input }

    var count: Int { active.count }

    /// Only a tab being carried needs a subscription. Releasing it after
    /// a normal drop must also remove the fallback for a lost gesture.
    func interruptions(escapes: Bool = false) -> AnyPublisher<Reason, Never> {
        Deferred { [weak self] in
            let id = UUID()
            let ticket = Ticket(escapes: escapes)
            self?.active[id] = ticket
            self?.listen()
            return ticket.end.handleEvents(receiveCancel: { [weak self] in self?.remove(id) })
        }.eraseToAnyPublisher()
    }

    private func listen() {
        guard monitor == nil, let input else { return }
        monitor = input.publisher(matching: [.leftMouseDown, .keyDown]).sink { [weak self] event in
            guard let self else { return }
            if event.value.type == .leftMouseDown {
                endAll()
            } else if event.value.keyCode == 53, NSEvent.pressedMouseButtons & 1 != 0 || Store.testing,
                      let (id, ticket) = active.first(where: { $0.value.escapes }) {
                remove(id)
                event.consume()
                ticket.end.send(.escape)
                ticket.end.send(completion: .finished)
            }
        }
    }

    private func remove(_ id: UUID) {
        active[id] = nil
        if active.isEmpty { monitor = nil }
    }

    func endAll() {
        let stale = active.values
        active.removeAll()
        monitor = nil
        for ticket in stale {
            ticket.end.send(.nextPress)
            ticket.end.send(completion: .finished)
        }
    }
}
