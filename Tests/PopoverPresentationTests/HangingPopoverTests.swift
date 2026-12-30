import AppKit
import SwiftUI
import XCTest
@testable import PopoverPresentation

@MainActor
final class HangingPopoverTests: XCTestCase {
    private final class Source {
        var calls = 0
        var content: Text {
            calls += 1
            return Text("Details")
        }
    }

    func testClosedRowsDoNotBuildOrRetainTheirPopupSource() {
        weak var released: Source?
        func makeRow(showing: Bool) -> some View {
            let source = Source()
            released = source
            let row = Text("Label").popover(isPresented: .constant(showing), hangingFrom: .bottom) {
                source.content
            }
            XCTAssertEqual(source.calls, showing ? 1 : 0)
            return row
        }
        let closed = makeRow(showing: false)
        withExtendedLifetime(closed) { XCTAssertNil(released) }
        let open = makeRow(showing: true)
        withExtendedLifetime(open) { XCTAssertNil(released) }
    }

    private final class State: ObservableObject {
        @Published var open = false
        var appearances = 0
        var disappearances = 0
    }

    private struct Row: View {
        @ObservedObject var state: State
        var body: some View {
            Text("Open")
                .popover(isPresented: $state.open, hangingFrom: .bottom) {
                    Text("Details")
                        .frame(width: 160, height: 80)
                        .onAppear { state.appearances += 1 }
                        .onDisappear { state.disappearances += 1 }
                }
        }
    }

    func testClosingAndReopeningAfterPlacementUsesTheCurrentBinding() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SEARCH_ONSCREEN_TESTS"] == "1",
                          "shows a popover on screen: SEARCH_ONSCREEN_TESTS=1 to run it")
        _ = NSApplication.shared
        let state = State()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        defer { state.open = false; window.close() }
        let host = NSHostingView(rootView: Row(state: state))
        window.contentView = host
        window.center()
        // With a group name, the request may precede its button's window.
        state.open = true
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        for turn in 1...2 {
            if turn > 1 { state.open = true }
            for _ in 0..<150 where state.appearances < turn {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(state.appearances, turn)
            state.open = false
            for _ in 0..<150 where state.disappearances < turn {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(state.disappearances, turn)
        }
    }
}
