import SwiftUI
import XCTest
@testable import Search

@MainActor
final class SettingsContentTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private final class Labels {
        let title = "Done"
    }

    func testConstructedSettingsDoNotKeepTheSourceOfTheirLabelsAlive() {
        weak var released: Labels?

        func makePanel() -> some View {
            let labels = Labels()
            released = labels
            return Plate("Preferences", close: Button("Done", systemImage: "xmark") {}) {
                GroupBlock(title: "Appearance", icon: "paintbrush") {
                    Card {
                        Line("Theme") { Text(labels.title) }
                        SettingRow(icon: "sun.min", title: "Light", detail: "Day") {
                            Text(labels.title)
                        }
                    }
                }
            } foot: {
                Text(labels.title)
            }
        }

        let panel = makePanel()
        withExtendedLifetime(panel) {
            XCTAssertNil(released)
        }
    }

    func testControlStylesDeliverOnePressAndRespectDisabledButtons() async throws {
        _ = NSApplication.shared
        var presses: [String] = []
        let content = HStack(spacing: 0) {
            Button("Save") { presses.append("save") }
                .buttonStyle(PillStyle(filled: true))
                .frame(width: 90)
            Button("Open") { presses.append("open") }
                .buttonStyle(PillStyle(glass: true))
                .frame(width: 90)
            Button("Remove") { presses.append("remove") }
                .buttonStyle(QuickStyle(tint: .red))
                .frame(width: 90)
            Button { presses.append("resume") } label: { QuickIcon("play", "Resume") }
                .buttonStyle(.plain)
                .frame(width: 90)
            Button("Close", systemImage: "xmark") { presses.append("close") }
                .buttonStyle(Door(help: "Done   esc"))
                .frame(width: 90)
            Button("Disabled") { presses.append("disabled") }
                .buttonStyle(PillStyle())
                .disabled(true)
                .frame(width: 90)
        }
        .frame(height: 50)
        let view = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 450, height: 50),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        for i in 0..<6 {
            let at = NSPoint(x: (CGFloat(i) + 0.5) * view.bounds.width / 6, y: view.bounds.midY)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let press = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseUp ? 0 : 1
                ))
                NSApp.sendEvent(press)
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        XCTAssertEqual(presses, ["save", "open", "remove", "resume", "close"])
    }
}
