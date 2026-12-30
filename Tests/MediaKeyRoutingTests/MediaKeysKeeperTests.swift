import Combine
import XCTest
@testable import MediaKeyRouting

/// Idea 1350: with Search in front, the tab paused last keeps the media keys
/// with no time limit; in the background, the ten-second hand-back stays.
@MainActor
final class MediaKeysKeeperTests: XCTestCase {
    final class FakeTab: HandsKeysBack {
        var handed = 0
        func handBack() { handed += 1 }
    }

    private final class Clock: MediaKeyClock {
        final class Tick {
            let signal = PassthroughSubject<Void, Never>()
            var isValid = true
            func fire() { signal.send() }
        }

        private(set) var latest: Tick?

        func deadline() -> AnyPublisher<Void, Never> {
            let tick = Tick()
            latest = tick
            return tick.signal.handleEvents(receiveCancel: { tick.isValid = false }).eraseToAnyPublisher()
        }
    }

    private let clock = Clock()

    private func keeper(active: Bool) -> (MediaKeysKeeper, CurrentValueSubject<Bool, Never>) {
        let activity = CurrentValueSubject<Bool, Never>(active)
        return (MediaKeysKeeper(activity: activity.eraseToAnyPublisher(),
                                preference: Just(false).eraseToAnyPublisher(), clock: clock), activity)
    }

    func testInFrontThePausedTabKeepsTheKeysForGood() {
        let (keeper, _) = keeper(active: true)
        let tab = FakeTab()
        XCTAssertNil(keeper.paused(tab))
        XCTAssertFalse(keeper.handsBack(tab), "ten seconds up, Search in front: kept")
        XCTAssertTrue(keeper.keeping)
    }

    func testInTheBackgroundTheTenSecondsStillHandThemBack() {
        let (keeper, _) = keeper(active: false)
        let tab = FakeTab()
        _ = keeper.paused(tab)
        XCTAssertTrue(keeper.handsBack(tab))
        XCTAssertNil(keeper.left(), "nothing was kept")
    }

    func testBriefSwitchBetweenWindowsKeepsAnOlderPause() throws {
        let (keeper, activity) = keeper(active: true)
        let tab = FakeTab()
        _ = keeper.paused(tab)
        XCTAssertFalse(keeper.handsBack(tab))
        activity.send(!activity.value)
        let first = try XCTUnwrap(clock.latest)
        XCTAssertEqual(tab.handed, 0)
        activity.send(!activity.value)
        XCTAssertFalse(first.isValid)
        XCTAssertTrue(keeper.keeping)

        activity.send(!activity.value)
        first.fire()
        XCTAssertEqual(tab.handed, 0)
        try XCTUnwrap(clock.latest).fire()
        XCTAssertEqual(tab.handed, 1)
        XCTAssertFalse(keeper.keeping)
        XCTAssertNil(keeper.left())
    }

    func testQuietTimerExpiringDuringWindowSwitchWaitsForGrace() throws {
        let (keeper, activity) = keeper(active: true)
        let tab = FakeTab()
        _ = keeper.paused(tab)
        activity.send(!activity.value)
        XCTAssertFalse(keeper.handsBack(tab))
        try XCTUnwrap(clock.latest).fire()
        XCTAssertEqual(tab.handed, 1)
    }

    func testResumingOrPausingAnotherWindowCancelsPendingRelease() throws {
        let (keeper, activity) = keeper(active: true)
        let first = FakeTab(), second = FakeTab()
        _ = keeper.paused(first)
        XCTAssertFalse(keeper.handsBack(first))
        activity.send(!activity.value)
        let pending = try XCTUnwrap(clock.latest)
        keeper.played(first)
        XCTAssertFalse(pending.isValid)
        XCTAssertEqual(first.handed, 0)

        activity.send(!activity.value)
        _ = keeper.paused(first)
        XCTAssertFalse(keeper.handsBack(first))
        activity.send(!activity.value)
        let next = try XCTUnwrap(clock.latest)
        XCTAssertTrue(keeper.paused(second) === first)
        XCTAssertFalse(next.isValid)
        XCTAssertTrue(keeper.handsBack(second))
    }

    func testOnlyTheTabPausedLastKeepsThem() {
        let (keeper, _) = keeper(active: true)
        let first = FakeTab(), second = FakeTab()
        _ = keeper.paused(first)
        XCTAssertNil(keeper.paused(second), "the first's ten seconds weren't up: nothing kept yet")
        XCTAssertTrue(keeper.handsBack(first), "paused before another: hands back as before")
        XCTAssertFalse(keeper.handsBack(second))
        let third = FakeTab()
        XCTAssertTrue(keeper.paused(third) === second, "a newer pause takes the keys from the one that kept them")
        XCTAssertFalse(keeper.keeping)
    }

    func testPlayingAgainEndsTheKeeping() {
        let (keeper, activity) = keeper(active: true)
        let tab = FakeTab()
        _ = keeper.paused(tab)
        XCTAssertFalse(keeper.handsBack(tab))
        keeper.played(tab)
        activity.send(!activity.value)
        XCTAssertNil(keeper.left(), "playing: nothing to hand back on leaving")
    }

    func testAPauseWhileAnotherAppIsInFrontHandsBackAfterItsTenSeconds() {
        let (keeper, activity) = keeper(active: false)
        let tab = FakeTab()
        _ = keeper.paused(tab)
        activity.send(!activity.value)
        XCTAssertFalse(keeper.handsBack(tab), "Search in front again when they ran out: kept")
    }

    func testKeepMediaKeysKeepsLastPausedTabInTheBackground() {
        let setting = CurrentValueSubject<Bool, Never>(true)
        let activity = CurrentValueSubject<Bool, Never>(false)
        let keeper = MediaKeysKeeper(activity: activity.eraseToAnyPublisher(),
                                     preference: setting.eraseToAnyPublisher(), clock: clock)

        let first = FakeTab(), second = FakeTab()
        XCTAssertNil(keeper.paused(first))
        XCTAssertFalse(keeper.handsBack(first), "with keep-in-background on, ten seconds in the background still keeps the keys")
        XCTAssertTrue(keeper.keeping)
        XCTAssertNil(keeper.left(), "going to the background does not hand back while the setting is on")
        XCTAssertTrue(keeper.keeping)

        // A newer paused tab still hands back the older kept tab.
        XCTAssertTrue(keeper.paused(second) === first)
        XCTAssertFalse(keeper.handsBack(second))
        XCTAssertTrue(keeper.keeping)

        // Turning the setting off while in the background hands back the kept tab.
        setting.send(false)
        XCTAssertEqual(second.handed, 1)
        XCTAssertFalse(keeper.keeping)

        // Turning it off while Search is active waits until Search leaves.
        setting.send(true)
        activity.send(true)
        _ = keeper.paused(first)
        XCTAssertFalse(keeper.handsBack(first))
        setting.send(false)
        XCTAssertEqual(first.handed, 0)
        activity.send(false)
        XCTAssertTrue(keeper.left() === first)
    }

    func testReleasingAnOwnerCancelsTheDeadlineWithoutRetainingTheTab() throws {
        let activity = CurrentValueSubject<Bool, Never>(true)
        var keeper: MediaKeysKeeper? = MediaKeysKeeper(activity: activity.eraseToAnyPublisher(),
                                                      preference: Just(false).eraseToAnyPublisher(), clock: clock)
        var tab: FakeTab? = FakeTab()
        weak var released = tab
        _ = keeper?.paused(try XCTUnwrap(tab))
        activity.send(false)
        let pending = try XCTUnwrap(clock.latest)
        tab = nil
        XCTAssertNil(released)
        keeper = nil
        XCTAssertFalse(pending.isValid)
    }

    func testSilenceAndAnAppSwitchDoNotShareTheirDeadlines() throws {
        let (keeper, activity) = keeper(active: true)
        let tab = FakeTab()
        _ = keeper.paused(tab)
        var quiet = 0
        let deadline = keeper.afterSilence().sink { quiet += 1 }
        let silence = try XCTUnwrap(clock.latest)
        activity.send(false)
        let absence = try XCTUnwrap(clock.latest)
        XCTAssertFalse(silence === absence)
        absence.fire()
        XCTAssertEqual(quiet, 0)
        silence.fire()
        silence.fire()
        XCTAssertEqual(quiet, 1)
        XCTAssertTrue(keeper.handsBack(tab))
        withExtendedLifetime(deadline) {}
    }
}
