import Combine
import SwiftUI
import AppKit

/// A new group's or folder's name field, given the keys: they stay with it
/// until a click, a key or its own end takes them. Given them once, as the
/// heading arrived, it could lose them unasked as the heading settled in the
/// column or the right-click menu closed (on macOS 27 a field moved within
/// its window lets go of its editing, see Omnibox's takeKeysBack): the name
/// then sat there with nothing to type into it. So it asks again a moment
/// later, and takes them back when they go with nobody asking for them.
@MainActor
final class NameFieldKeys {
    enum Action: Equatable {
        case take, retry, restore, finish
    }

    private let commands = PassthroughSubject<Action, Never>()
    var actions: AnyPublisher<Action, Never> { commands.eraseToAnyPublisher() }

    /// The opening click predates this field. A later field in another
    /// window must not change which events belong to this one.
    private var askedAt: TimeInterval?
    private var requests: AnyCancellable?
    private var recovery: AnyCancellable?

    func begin(at time: TimeInterval) {
        cancel()
        askedAt = time
        requests = Publishers.Merge3(
            Just(Action.take).receive(on: DispatchQueue.main),
            Just(Action.retry).delay(for: .milliseconds(300), scheduler: DispatchQueue.main),
            Just(Action.retry).delay(for: .milliseconds(700), scheduler: DispatchQueue.main)
        ).sink { [weak self] in self?.commands.send($0) }
    }

    /// Wait for SwiftUI to finish moving the responder. Return the keys
    /// only when a later click or key didn't deliberately take them away.
    func lost(type: NSEvent.EventType?, at time: TimeInterval?) {
        guard let askedAt else { return }
        let deliberate: Bool
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown:
            deliberate = (time ?? askedAt) > askedAt
        default:
            deliberate = false
        }
        recovery = Just(deliberate ? Action.finish : .restore)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.commands.send($0) }
    }

    func cancel() {
        askedAt = nil
        requests = nil
        recovery = nil
    }
}

private struct NameFieldFocus: ViewModifier {
    @Binding var editing: Bool
    @FocusState private var focused: Bool
    @State private var keys = NameFieldKeys()

    func body(content: Content) -> some View {
        content.focused($focused)
            .onAppear { keys.begin(at: ProcessInfo.processInfo.systemUptime) }
            .onDisappear { keys.cancel() }
            .onChange(of: focused) { _, now in
                guard editing, !now else { return }
                let event = NSApp.currentEvent
                keys.lost(type: event?.type, at: event?.timestamp)
            }
            .onReceive(keys.actions) { action in
                guard editing else { return }
                switch action {
                case .finish:
                    editing = false
                case .take:
                    focused = true
                case .retry, .restore:
                    guard !(NSApp.keyWindow?.firstResponder is NSText) else { return }
                    // Only a scheduled retry asks again from false. Doing
                    // that during focus recovery can start another loss.
                    if action == .retry { focused = false }
                    focused = true
                }
            }
    }
}

extension View {
    /// Drawn only while editing. Ending the edit commits the draft.
    func keepsNameKeys(_ editing: Binding<Bool>) -> some View {
        modifier(NameFieldFocus(editing: editing))
    }
}
