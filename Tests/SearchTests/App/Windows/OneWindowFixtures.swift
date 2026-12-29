import AppKit
import Combine
import XCTest
@testable import Search

/// A window whose full screen is a flag, told about as macOS tells.
final class TestFullScreenWindow: NSWindow, ProfileWindowVisibility {
    var tucked = false
    var full = false
    var shown = false
    var outWhileFull = false
    var turns: [Bool] = []
    /// Holds the end of a turn back, as a slow animation would.
    var holding = false
    private var held: Notification.Name?

    convenience init(_ shown: Bool, full: Bool = false) {
        self.init(contentRect: NSRect(x: 100, y: 100, width: 800, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        self.shown = shown
        tucked = shown
        self.full = full
        isReleasedWhenClosed = false
    }
    override var styleMask: NSWindow.StyleMask {
        get { full ? super.styleMask.union(.fullScreen) : super.styleMask.subtracting(.fullScreen) }
        set { super.styleMask = newValue.subtracting(.fullScreen) }
    }
    override var isVisible: Bool { shown }
    override func makeKeyAndOrderFront(_ sender: Any?) { shown = true }
    override func orderFront(_ sender: Any?) { shown = true }
    override func order(_ place: NSWindow.OrderingMode, relativeTo other: Int) { shown = place != .out }
    override func orderOut(_ sender: Any?) {
        if full { outWhileFull = true }
        shown = false
    }
    override func toggleFullScreen(_ sender: Any?) {
        full.toggle()
        turns.append(full)
        let name = full ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification
        if holding { held = name }
        else { NotificationCenter.default.post(name: name, object: self) }
    }
    func finish() {
        guard let name = held else { return }
        held = nil
        NotificationCenter.default.post(name: name, object: self)
    }
}

extension XCTestCase {
    /// Two tucked browsers: `open` makes their windows without showing them.
    /// Closed once the test is over as a deleted profile's are, after any
    /// teardown block added later.
    @MainActor func tuckedPair(in windows: Browsers) -> (Browser, Browser) {
        let a = windows.makeWindow(record: WindowRecord()), b = windows.makeWindow(record: WindowRecord())
        a.tucked = true; b.tucked = true
        windows.open(a, frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        windows.open(b, frame: NSRect(x: 50, y: 50, width: 700, height: 500))
        addTeardownBlock {
            for browser in [a, b] where windows.all.contains(where: { $0 === browser }) { windows.discard(browser) }
        }
        return (a, b)
    }

    /// Both of these transfers are uncovered. The view must already have
    /// moved by the next turn, including when the user has switched back.
    @MainActor func afterTheMove(in window: NSWindow, registry windows: Browsers) async {
        let counts = Just(()).receive(on: DispatchQueue.main).map { windows.slot(of: window)?.shown.count }
        for await count in counts.values {
            XCTAssertEqual(count, 1)
            return
        }
        XCTFail("The window did not report its state")
    }
}
