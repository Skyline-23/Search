import AppKit
import SwiftUI
import XCTest
@testable import Search

/// Settings › Appearance › Reduce animations (Motion.instant): off unless
/// turned on, kept, and with it on nothing in Search's interface moves.
@MainActor
final class ReduceAnimationsTests: XCTestCase {
    func testOffUnlessTurnedOn() {
        let prefs = isolatedPreferences()
        XCTAssertFalse(prefs.instantMotion)
        XCTAssertNil(prefs.store.object(forKey: Motion.instantKey))
    }

    func testTheSwitchIsKeptAndReadAgainAtLaunch() {
        let store = isolatedSettings()
        let environment = PreferenceEnvironment.isolated
        let first = isolatedPreferences(store: store, environment: environment)
        first.instantMotion = true
        XCTAssertTrue(store.bool(forKey: Motion.instantKey))
        let next = isolatedPreferences(store: store, environment: environment)
        XCTAssertTrue(next.instantMotion)
        next.instantMotion = false
        XCTAssertFalse(next.motion.instant)
        XCTAssertTrue(first.motion.instant)
        XCTAssertFalse(store.bool(forKey: Motion.instantKey))
        XCTAssertTrue(first.instantMotion)
    }

    func testMotionReadsTheCurrentDesktopAtTransitionTime() {
        @MainActor final class Desktop: Motion.System {
            var reduceMotion = false
            var conservePower = false
        }
        let desktop = Desktop()
        let motion = Motion(system: desktop)
        XCTAssertFalse(motion.systemReducesMotion)
        XCTAssertFalse(motion.light)
        desktop.reduceMotion = true
        desktop.conservePower = true
        XCTAssertTrue(motion.systemReducesMotion)
        XCTAssertTrue(motion.light)
        motion.lightOn = false
        XCTAssertFalse(motion.light)
    }

    func testWindowAnimationsFollowOnlyTheirOwnApplication() {
        var input = PreferenceEnvironment.isolated
        input.motion = Motion.Fixed(reduceMotion: true, conservePower: true)
        let first = isolatedPreferences(environment: input)
        let second = isolatedPreferences()
        let policy = first.motion
        first.slidesColumn = true
        first.lightMotion = true
        XCTAssertTrue(policy.light)
        XCTAssertTrue(policy.reduced)
        XCTAssertTrue(policy.fadesColumn)
        XCTAssertEqual(policy.slide(out: true), 0.26)
        XCTAssertEqual(policy.seconds(0.2), 0.2)
        first.instantMotion = true
        first.lightMotion = false
        XCTAssertFalse(policy.light)
        XCTAssertFalse(policy.fadesColumn)
        XCTAssertEqual(policy.seconds(0.2), 0)
        XCTAssertFalse(second.motion.reduced)
        XCTAssertFalse(second.motion.light)
        XCTAssertNil(second.motion.slide(out: false))
        XCTAssertEqual(second.motion.seconds(0.2), 0.2)
        policy.testReduceMotion = false
        first.instantMotion = false
        XCTAssertFalse(policy.reduced)
        XCTAssertNotNil(policy.folding(out: true))
        XCTAssertEqual(policy.columnAway, 0.22)
    }

    /// ⌘1–⌘9's highlight moves on glide and quick, a space on its own
    /// ease-out behind transitions.reduced, a page's first frame on seconds.
    func testOnEveryTransitionIsImmediate() {
        let transitions = TransitionPolicy(instant: true, reduceMotion: false)
        XCTAssertTrue(transitions.reduced)
        XCTAssertNil(transitions.glide(light: false))
        XCTAssertNil(transitions.settle(light: false))
        XCTAssertNil(transitions.quick)
        XCTAssertNil(transitions.folding(out: true, slide: nil))
        XCTAssertNil(transitions.folding(out: false, slide: nil))
        XCTAssertNil(transitions.timed(.easeOut(duration: 0.2)))
        XCTAssertEqual(transitions.seconds(0.12), 0)
        // Low Power Mode's short ease-out is still a movement.
        XCTAssertNil(transitions.glide(light: true))
        XCTAssertNil(transitions.settle(light: true))
    }

    func testOffEverythingMovesAsBefore() {
        let transitions = TransitionPolicy(instant: false, reduceMotion: false)
        XCTAssertFalse(transitions.reduced)
        XCTAssertNotNil(transitions.glide(light: false))
        XCTAssertNotNil(transitions.settle(light: false))
        XCTAssertNotNil(transitions.quick)
        XCTAssertNotNil(transitions.folding(out: true, slide: nil))
        XCTAssertNotNil(transitions.timed(.easeOut(duration: 0.2)))
        XCTAssertEqual(transitions.seconds(0.12), 0.12)
    }

    /// Reduce Motion alone keeps its fades; Reduce animations takes those too.
    func testReduceMotionAloneKeepsItsFades() {
        var transitions = TransitionPolicy(instant: false, reduceMotion: true)
        XCTAssertTrue(transitions.reduced)
        XCTAssertNil(transitions.glide(light: false))
        XCTAssertEqual(transitions.seconds(0.12), 0.12)
        transitions.instant = true
        XCTAssertEqual(transitions.seconds(0.12), 0)
    }
}
