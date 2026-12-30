import Combine
import SwiftUI
import XCTest
@testable import DevToolsFull

final class PanelKeyTests: XCTestCase {
    @MainActor
    func testIdenticalDOMRowsRouteDropsOnlyToTheirOwnInspection() {
        let first = DeveloperElementsKeys()
        let second = DeveloperElementsKeys()
        let counter = DeveloperDOMRowCounter()
        let node = DeveloperToolsSession.DOMNode(id: 12, parent: nil, type: 1, name: "div", text: "",
                                                 attributes: [], children: [], count: 0)
        let row = DeveloperDOMTreeModel.Row(node: node, depth: 0, expanded: false)
        func plain(_ input: DeveloperDOMRowInput) -> DeveloperDOMPlainRow<EmptyView> {
            DeveloperDOMPlainRow(rowCounter: counter, row: row, line: AttributedString("div"),
                                 found: false, hidden: false, layout: nil, badges: [],
                                 overlayShown: false, dropTarget: false, wraps: false, width: 320,
                                 input: input, menu: { EmptyView() })
        }

        let cached = plain(first.rows)
        XCTAssertEqual(cached, plain(first.rows))
        XCTAssertNotEqual(cached, plain(second.rows))

        var drops: [Int] = []
        let active = first.rows.events.sink { request in
            guard case .drop(let source, let destination, let upper) = request.command,
                  destination.id == row.id, upper else { return }
            drops.append(source)
            request.handled = true
        }
        let drop = DeveloperDOMRowCommand.drop(8, on: node, upper: true)
        XCTAssertTrue(cached.input.send(drop))
        XCTAssertFalse(second.rows.send(drop))
        active.cancel()
        XCTAssertFalse(cached.input.send(drop))
        XCTAssertEqual(drops, [8])
    }

    @MainActor
    func testTabLabelsAreValuesAndClosedSheetsDoNotConstructTheirContents() {
        final class Names {
            func title(_ tab: Int) -> String { "Tab \(tab)" }
        }
        weak var names: Names?
        var constructions = 0
        func content() -> Text {
            constructions += 1
            return Text("Contents")
        }
        let built: AnyView
        do {
            let owner = Names()
            names = owner
            let tabs = DeveloperTabBar([1, 2], selection: .constant(1), title: owner.title, identifier: owner.title)
            built = AnyView(tabs.developerSheet(isPresented: .constant(false)) { content() })
        }
        withExtendedLifetime(built) {
            XCTAssertNil(names)
            XCTAssertEqual(constructions, 0)
        }
    }

    @MainActor
    func testBothSheetBindingsPresentReplaceAndDismiss() async throws {
        _ = NSApplication.shared
        let state = SheetState()
        let sheets = DeveloperSheets()
        let host = NSHostingView(rootView: SheetHost(state: state).environmentObject(sheets))
        let frame = NSRect(x: -20_000, y: -20_000, width: 260, height: 160)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        state.shown = true
        for _ in 0..<100 where sheets.front == nil { try await Task.sleep(for: .milliseconds(20)) }
        let first = try XCTUnwrap(sheets.front?.presentation)
        sheets.closeFront()
        for _ in 0..<100 where sheets.front != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(state.shown)
        XCTAssertNil(sheets.front)

        state.item = SheetState.Item()
        for _ in 0..<100 where sheets.front == nil { try await Task.sleep(for: .milliseconds(20)) }
        let second = try XCTUnwrap(sheets.front?.presentation)
        XCTAssertNotEqual(first, second)
        state.item = SheetState.Item()
        for _ in 0..<100 where sheets.front?.presentation == second { try await Task.sleep(for: .milliseconds(20)) }
        let third = try XCTUnwrap(sheets.front?.presentation)
        XCTAssertNotEqual(second, third)
        sheets.close(second)
        XCTAssertNotNil(state.item)
        sheets.close(third)
        for _ in 0..<100 where sheets.front != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(state.item)
        XCTAssertNil(sheets.front)
    }

    @MainActor
    func testStaleDismissalsCannotCloseAReplacementSheet() throws {
        let sheets = DeveloperSheets()
        let owner = UUID()
        var closed: [UUID] = []
        let token = sheets.dismissals.sink { closed.append($0) }
        defer { token.cancel() }

        sheets.present(id: owner, content: AnyView(EmptyView()))
        let old = DeveloperDismissAction(sheets: sheets, id: try XCTUnwrap(sheets.front?.presentation))
        sheets.present(id: owner, content: AnyView(EmptyView()))
        old()
        XCTAssertTrue(closed.isEmpty)
        sheets.closeFront()
        XCTAssertEqual(closed, [owner])
        sheets.withdraw(owner)
        sheets.closeFront()
        XCTAssertEqual(closed, [owner])
    }

    @MainActor
    func testOnlyTheCurrentPanelCanConsumeAnEventBeforeItReturnsToAppKit() {
        let left = DeveloperPanelKeys()
        let right = DeveloperPanelKeys()
        var seen: [DeveloperPanelKeys.Network] = []
        let receipt = left.network.events.sink { request in
            seen.append(request.command)
            request.handled = request.command != .detailsOpen
        }
        XCTAssertFalse(right.network.send(.find))
        XCTAssertTrue(left.network.send(.find))
        XCTAssertFalse(left.performance.send(.find))
        XCTAssertFalse(left.network.send(.detailsOpen))
        XCTAssertTrue(left.network.send(.closeDetails))
        receipt.cancel()
        XCTAssertFalse(left.network.send(.find))
        XCTAssertEqual(seen, [.find, .detailsOpen, .closeDetails])
    }
}

@MainActor
private final class SheetState: ObservableObject {
    struct Item: Identifiable {
        let id = UUID()
    }
    @Published var shown = false
    @Published var item: Item?
}

private struct SheetHost: View {
    @ObservedObject var state: SheetState

    var body: some View {
        Color.clear
            .developerSheet(isPresented: $state.shown) { Text("Settings") }
            .developerSheet(item: $state.item) { Text($0.id.uuidString) }
    }
}
