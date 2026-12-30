import Combine
import PlaybackRules
import SwiftUI
import WebKit
import XCTest
@testable import Search

@MainActor final class HoverPlayerTests: WindowTestCase {
    override class func setUp() { TestWorld.enter(); super.setUp() }

    func testTimeline() throws {
        let sample = try XCTUnwrap(SpotifyBridge.timing("41500|200000"))
        XCTAssertEqual(sample.position, 41.5)
        XCTAssertEqual(sample.duration, 200)
        XCTAssertTrue(SpotifyBridge.seekScript(12.25).contains("12250 / 1000"))
    }

    func testSpotifySeeking() async throws {
        let source = FakeSpotify()
        source.reply = .playing(SpotifyTrack(title: "Track", artist: "Artist"))
        source.timing = MediaTimeline(15, 180)
        let player = SpotifyPlayer(source: source, sessions: nil)
        player.seekFromRow(1)
        await player.refresh()
        let timing = await player.timingFromRow()
        XCTAssertEqual(timing?.duration, 180)
        player.seekFromRow(120)
        player.pauseFromRow()
        player.seekFromRow(21)
        player.seekFromRow(.nan)
        player.close()
        player.seekFromRow(80)
        XCTAssertEqual(source.seeks, [120, 21])
    }

    func testWebMediaControls() async throws {
        guard let fixture = ProcessInfo.processInfo.environment["SEARCH_SILENT_VIDEO"] else { throw XCTSkip("Supply a silent 30-second MP4") }
        _ = NSApplication.shared
        let tab = Tab(services: testWindows.pageServices, bench: true)
        let web = tab.web
        web.frame = NSRect(x: 0, y: 0, width: 500, height: 320)
        let window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = web
        defer { window.contentView = nil }
        let movie = try Data(contentsOf: URL(fileURLWithPath: fixture)).base64EncodedString()
        web.loadHTMLString("<video muted playsinline preload=auto src='data:video/mp4;base64,\(movie)'></video>",
                           baseURL: URL(string: "https://video.example/"))
        for _ in 0..<200 {
            if (try? await web.evaluateJavaScript("document.querySelector('video')?.readyState >= 2")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        _ = try await web.callAsyncJavaScript("let v=document.querySelector('video'); v.muted=true; v.play().catch(()=>{}); return true", contentWorld: Web.world)
        let result = await WebPlayback.current(tab)
        let media = try XCTUnwrap(result)
        media.setVolume(0.42)
        let level = try await web.evaluateJavaScript("document.querySelector('video').volume") as? Double
        XCTAssertEqual(level ?? -1, 0.42, accuracy: 0.01)
        let time = try XCTUnwrap(media.timeline)
        XCTAssertEqual(time.duration, 30, accuracy: 0.3)
        _ = try await web.callAsyncJavaScript("return " + Player.still, contentWorld: Web.world)
        for expected in [24.0, 14.0, 4.5] {
            media.seek(expected)
            try await Task.sleep(for: .milliseconds(180))
            let current = await WebPlayback.current(tab)
            XCTAssertEqual(current?.timeline?.position ?? -1, expected, accuracy: 0.3)
        }
        _ = try await web.evaluateJavaScript("document.querySelector('video').remove(); true")
        let stale = try await web.callAsyncJavaScript(WebPlayback.move, arguments: ["token": media.token, "seconds": 20], contentWorld: Web.world)
        XCTAssertEqual(stale as? Bool, false)
    }

    func testClicksStayWithThePlayerThatOwnsEachCard() async throws {
        _ = NSApplication.shared
        let web = PassthroughSubject<PlaybackCommand, Never>()
        let tracks = PassthroughSubject<PlaybackCommand, Never>()
        var video: [PlaybackCommand] = []
        var songs: [PlaybackCommand] = []
        let videoSink = web.sink { video.append($0) }
        let songSink = tracks.sink { songs.append($0) }
        defer { videoSink.cancel(); songSink.cancel() }
        let width: CGFloat = 234
        let content = HStack(spacing: 0) {
            PlaybackCard(title: "Video", subtitle: "", icon: nil, monogram: "V", paused: false,
                         timing: MediaTimeline(25, 100), dragging: .constant(false), controls: .web, commands: web)
                .frame(width: width)
            PlaybackCard(title: "Song", subtitle: "", icon: nil, monogram: "S", paused: true,
                         timing: nil, dragging: .constant(false), controls: .tracks, commands: tracks)
                .frame(width: width)
        }
        let view = NSHostingView(rootView: content)
        let frame = NSRect(x: -20_000, y: -20_000, width: width * 2, height: PlaybackCard.height)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))

        // Each row has an icon and three transport controls, 21 points
        // wide with a 9-point inset and equal space between them.
        for slot in 0..<4 {
            let x = 9 + 10.5 + CGFloat(slot) * (width - 18 - 21) / 3
            for origin in [CGFloat.zero, width] {
                let at = NSPoint(x: origin + x, y: 17)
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
        }
        XCTAssertEqual(video, [.open, .seek(15), .toggle, .seek(35)])
        XCTAssertEqual(songs, [.open, .previous, .toggle, .next])
    }

    func testCardLayout() async throws {
        _ = NSApplication.shared
        for appearanceName: NSAppearance.Name in [.aqua, .darkAqua] {
            for width: CGFloat in [135, 230, 320] {
                let card = PlaybackCard(title: "Probability Class 12 • Lesson 4", subtitle: "Study sessions",
                                        icon: nil, monogram: "Y", paused: false, timing: MediaTimeline(1180, 2045),
                                        dragging: .constant(false), controls: .web, commands: .init(), volume: 0.9)
                let host = NSHostingView(rootView: card.frame(width: width))
                host.appearance = NSAppearance(named: appearanceName)
                let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: 68),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(60))
                XCTAssertEqual(host.bounds.width, width, accuracy: 1)
                XCTAssertEqual(host.bounds.height, 68, accuracy: 1)
            }
        }
    }

    func testMotionReducedHonoursReduceAnimations() {
        let wasInstant = testWindows.preferences.motion.instant
        let wasTestReduce = testWindows.preferences.motion.testReduceMotion
        defer {
            testWindows.preferences.motion.instant = wasInstant
            testWindows.preferences.motion.testReduceMotion = wasTestReduce
        }
        testWindows.preferences.motion.testReduceMotion = false
        testWindows.preferences.motion.instant = false
        XCTAssertFalse(testWindows.preferences.motion.reduced)
        XCTAssertNotNil(testWindows.preferences.motion.glide)
        testWindows.preferences.motion.instant = true
        XCTAssertTrue(testWindows.preferences.motion.reduced)
        XCTAssertNil(testWindows.preferences.motion.glide)
        XCTAssertNil(testWindows.preferences.motion.quick)
    }
}
