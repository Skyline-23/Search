import PlaybackRules
import XCTest

final class PlaybackRulesTests: XCTestCase {
    func testRejectsInvalidTimelines() {
        XCTAssertNil(MediaTimeline(0, .infinity))
        XCTAssertNil(MediaTimeline(.nan, 90))
        XCTAssertNil(MediaTimeline(0, 0))
        XCTAssertNil(MediaTimeline(0, -1))
        XCTAssertNil(MediaTimeline(0, 1e10))
    }

    func testSeekingStaysOnTheTimeline() throws {
        var time = try XCTUnwrap(MediaTimeline(-7, 200))
        XCTAssertEqual(time.position, 0)
        XCTAssertEqual(time.target(-0.5), 0)
        XCTAssertEqual(time.target(0.8), 160)
        XCTAssertEqual(time.target(2), 200)
        time.seek(to: 87)
        time.seek(to: .nan)
        XCTAssertEqual(time.position, 87)
        time.seek(to: 230)
        XCTAssertEqual(time.position, 200)
        time.seek(to: -23)
        XCTAssertEqual(time.position, 0)
    }

    func testClock() {
        XCTAssertEqual(MediaTimeline.clock(59.8), "0:59")
        XCTAssertEqual(MediaTimeline.clock(120), "2:00")
        XCTAssertEqual(MediaTimeline.clock(3661), "1:01:01")
        XCTAssertEqual(MediaTimeline.clock(.infinity), "0:00")
        XCTAssertEqual(MediaTimeline.clock(.nan), "0:00")
        XCTAssertEqual(MediaTimeline.clock(Double(Int.max)), "0:00")
    }

    func testTracksSkipWithoutWaitingForATimeline() {
        XCTAssertEqual(PlaybackControls.tracks.skip(forward: false, in: nil), .previous)
        XCTAssertEqual(PlaybackControls.tracks.skip(forward: true, in: MediaTimeline(4, 6)), .next)
        XCTAssertTrue(PlaybackControls.tracks.canClose(paused: false))
        XCTAssertFalse(PlaybackControls.web.canClose(paused: false))
        XCTAssertTrue(PlaybackControls.web.canClose(paused: true))
    }

    func testWebSkipsByTenSecondsAndStopsAtTheEnds() throws {
        let web = PlaybackControls.web
        XCTAssertNil(web.skip(forward: false, in: nil))
        XCTAssertNil(web.skip(forward: true, in: nil))
        let start = try XCTUnwrap(MediaTimeline(4, 100))
        let end = try XCTUnwrap(MediaTimeline(95, 100))
        XCTAssertEqual(web.skip(forward: false, in: start), .seek(0))
        XCTAssertEqual(web.skip(forward: true, in: start), .seek(14))
        XCTAssertEqual(web.skip(forward: false, in: end), .seek(85))
        XCTAssertEqual(web.skip(forward: true, in: end), .seek(100))
    }

    func testTimePreviewsBeforeCommittingButVolumeChangesLive() throws {
        let timeline = try XCTUnwrap(MediaTimeline(23, 64))
        let time = PlaybackScale.time(timeline)
        XCTAssertFalse(time.live)
        XCTAssertEqual(time.value(at: 0.25), 16)
        XCTAssertEqual(time.command(at: 0.25), .seek(16))
        XCTAssertEqual(time.step(from: 61, forward: true), .seek(64))
        let volume = PlaybackScale.volume
        XCTAssertTrue(volume.live)
        XCTAssertEqual(volume.command(at: 0.25), .volume(0.25))
        XCTAssertEqual(volume.step(from: 0.25, forward: true), .volume(0.30))
        XCTAssertEqual(volume.step(from: 0.99, forward: true), .volume(1))
        XCTAssertEqual(volume.step(from: 0.04, forward: false), .volume(0))
    }
}
