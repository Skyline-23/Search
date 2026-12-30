// A plain WKWebView, no window ever shown, given the same trackpad gestures
// and mouse wheel notches as Tests/scroll_chain_menu.py gives Search through
// the bench, over the same menu page: what WebKit itself does (idea 1492).
//
//   swiftc -swift-version 6 -strict-concurrency=complete -O Tests/ScrollPlain/main.swift -o build/scroll-plain && build/scroll-plain URL
// Prints one JSON line per page: the menu's and the page's scroll after a
// gesture past the menu's end, after a second, and after 30 notches.
import AppKit
import Combine
import WebKit

let base = CommandLine.arguments[1]
NSApplication.shared.setActivationPolicy(.prohibited)
let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1280, height: 800),
                      styleMask: [.borderless], backing: .buffered, defer: false)
let web = WKWebView(frame: window.contentView!.bounds, configuration: WKWebViewConfiguration())
window.contentView!.addSubview(web)

final class Loaded: NSObject, WKNavigationDelegate {
    let finished = PassthroughSubject<Void, Never>()
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished.send(()) }
}
let loaded = Loaded()
web.navigationDelegate = loaded

@MainActor func over() -> CGPoint {
    let middle = web.convert(NSPoint(x: web.bounds.midX, y: web.bounds.midY), to: nil)
    return CGPoint(x: middle.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - middle.y)
}
/// As the bench's "wheel": a trackpad's phases, in points.
@MainActor func pad(_ phase: Int64, _ y: Double) {
    guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: 0, wheel3: 0) else { return }
    cg.location = over()
    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
    cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: y)
    cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(y))
    if let e = NSEvent(cgEvent: cg) { web.scrollWheel(with: e) }
}
/// As the bench's "notches": a wheel that steps in lines.
@MainActor func notch() {
    guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0) else { return }
    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
    cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -1)
    cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -1)
    cg.location = over()
    if let e = NSEvent(cgEvent: cg) { web.scrollWheel(with: e) }
}

@MainActor func state() async -> String {
    let script = "JSON.stringify([document.getElementById('menu').scrollTop, scrollY])"
    return (try? await web.evaluateJavaScript(script) as? String) ?? "?"
}

@MainActor func reset() async throws {
    _ = try await web.evaluateJavaScript("document.getElementById('menu').scrollTop = 0; scrollTo(0, 0); 1")
    try await Task.sleep(for: .milliseconds(400))
}

@MainActor func gesture(_ dy: Double, steps: Int, ms: Double) async throws {
    pad(128, 0)
    pad(1, 0)
    let start = ContinuousClock.now
    for n in 1...steps {
        try await Task.sleep(until: start + .milliseconds(ms * Double(n) / Double(steps)), clock: .continuous)
        pad(2, dy / Double(steps))
    }
    pad(4, 0)
    try await Task.sleep(until: start + .milliseconds(ms + 600), clock: .continuous)
}

Task { @MainActor in
    do {
        for q in ["", "?contain", "?contain&listener", "?listener"] {
            web.load(URLRequest(url: URL(string: base + q)!))
            for await _ in loaded.finished.values { break }
            try await Task.sleep(for: .milliseconds(500))
            try await reset()
            try await gesture(-1500, steps: 15, ms: 300)
            let first = await state()
            try await gesture(-400, steps: 8, ms: 200)
            let second = await state()
            try await reset()
            let start = ContinuousClock.now
            for n in 0..<30 {
                try await Task.sleep(until: start + .milliseconds(50 + n * 60), clock: .continuous)
                notch()
            }
            try await Task.sleep(until: start + .milliseconds(2450), clock: .continuous)
            let notches = await state()
            print("{\"page\": \"\(q.isEmpty ? "plain" : q)\", \"first\": \(first), \"second\": \(second), \"notches\": \(notches)}")
        }
        exit(0)
    } catch {
        print(error)
        exit(1)
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 120) { exit(2) }
NSApplication.shared.run()
