import Combine
import SwiftUI

/// DevTools' sheets, drawn the way the browser draws a panel over a page
/// (PanelSheet): the window dimmed under a card. An AppKit sheet would
/// hang from the window's title bar, grey out its close light and leave
/// the other two lit; this keeps the window's lights as they always are,
/// over the same dimmed ground as everything else.
///
/// A view asks for one with `.developerSheet(isPresented:)` or
/// `.developerSheet(item:)`, as it would `.sheet`; whichever window holds
/// DevTools draws it (DeveloperSheetLayer). Its content closes itself with
/// `@Environment(\.developerDismiss)`, as with `\.dismiss`.
@MainActor
final class DeveloperSheets: ObservableObject {

    struct Front {
        let id: UUID
        let presentation = UUID()
        let content: AnyView
    }

    @Published private(set) var front: Front?
    /// The card as last laid out, and the room it had: for tests
    /// (FullAutomation "settings"). Not published: nothing redraws for it.
    var drawn: (card: CGSize, room: CGSize)?

    private let dismissal = PassthroughSubject<UUID, Never>()
    var dismissals: AnyPublisher<UUID, Never> { dismissal.eraseToAnyPublisher() }

    func present(id: UUID, content: AnyView) {
        front = Front(id: id, content: content)
    }

    /// Takes down the sheet `id` asked for, if it is still the one up.
    func withdraw(_ id: UUID) {
        if front?.id == id { front = nil }
    }

    /// Esc, a click on the dimmed ground, the card's own cross.
    func closeFront() {
        if let front { close(front.presentation) }
    }

    func close(_ presentation: UUID) {
        if let front, front.presentation == presentation { dismissal.send(front.id) }
    }
}

/// What a DevTools sheet's content calls to close itself.
struct DeveloperDismissAction: Sendable {
    weak var sheets: DeveloperSheets?
    var id: UUID?

    @MainActor func callAsFunction() {
        if let id { sheets?.close(id) }
    }
}

private struct DeveloperDismissKey: EnvironmentKey {
    static let defaultValue = DeveloperDismissAction()
}

extension EnvironmentValues {
    var developerDismiss: DeveloperDismissAction {
        get { self[DeveloperDismissKey.self] }
        set { self[DeveloperDismissKey.self] = newValue }
    }
}

extension View {
    func developerSheet<Sheet: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                     @ViewBuilder content: @escaping () -> Sheet) -> some View {
        modifier(DeveloperSheetModifier(isPresented: isPresented, onDismiss: onDismiss, sheet: content))
    }

    func developerSheet<Item: Identifiable, Sheet: View>(item: Binding<Item?>,
                                                         @ViewBuilder content: @escaping (Item) -> Sheet) -> some View {
        modifier(DeveloperItemSheetModifier(item: item, sheet: content))
    }
}

private struct DeveloperSheetModifier<Sheet: View>: ViewModifier {
    @Binding var isPresented: Bool
    let onDismiss: (() -> Void)?
    let sheet: () -> Sheet
    @EnvironmentObject private var sheets: DeveloperSheets
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { was, shown in
                if shown {
                    sheets.present(id: id, content: AnyView(sheet()))
                } else {
                    sheets.withdraw(id)
                    if was { onDismiss?() }
                }
            }
            .onReceive(sheets.dismissals) { if $0 == id { isPresented = false } }
            .onDisappear { sheets.withdraw(id) }
    }
}

private struct DeveloperItemSheetModifier<Item: Identifiable, Sheet: View>: ViewModifier {
    @Binding var item: Item?
    let sheet: (Item) -> Sheet
    @EnvironmentObject private var sheets: DeveloperSheets
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: item?.id, initial: true) { _, _ in
                if let item {
                    sheets.present(id: id, content: AnyView(sheet(item)))
                } else {
                    sheets.withdraw(id)
                }
            }
            .onReceive(sheets.dismissals) { if $0 == id { item = nil } }
            .onDisappear { sheets.withdraw(id) }
    }
}

/// Where DevTools' sheets are drawn: over the tools themselves, docked or
/// in their own window, and inside them, as Chrome's are: a card no bigger
/// than the room, with less margin round it when the room is small. A
/// panel docked down a side is 485 points wide to start with, and Settings
/// was its own 720 × 520 whatever the room, cut off on both sides (idea 1257).
struct DeveloperSheetLayer: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ObservedObject var sheets: DeveloperSheets
    @ObservedObject var tools: DeveloperTools

    private var here: Bool { tools.session != nil }

    var body: some View {
        GeometryReader { room in
            let margin: CGFloat = min(room.size.width, room.size.height) < 480 ? 8 : 24
            ZStack {
                if let front = sheets.front, here {
                    PanelSheet(close: { sheets.close(front.presentation) }) {
                        front.content
                            .environment(\.developerDismiss, DeveloperDismissAction(sheets: sheets, id: front.presentation))
                            .tint(DeveloperToolsStyle.tint)
                            .toggleStyle(.developerCheckbox)
                            .buttonStyle(PillStyle())
                            .plateCard()
                            .onGeometryChange(for: CGSize.self) { $0.size } action: { [sheets] in
                                sheets.drawn = ($0, room.size)
                            }
                            .frame(maxWidth: max(0, room.size.width - 2 * margin),
                                   maxHeight: max(0, room.size.height - 2 * margin))
                            .padding(margin)
                    }
                    .id(front.id)
                }
            }
            .frame(width: room.size.width, height: room.size.height)
        }
        .animation(reduced ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: sheets.front?.id)
    }
}
