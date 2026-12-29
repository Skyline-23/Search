import XCTest
import TabPolicy

final class SleepPowerTests: XCTestCase {
    private func waits(switchOn: Bool, lowPower: Bool, override: TimeInterval = 0) -> [SleepPace: TimeInterval] {
        Dictionary(uniqueKeysWithValues: SleepPace.allCases.map {
            ($0, $0.wait(lowPower: lowPower, savesPower: switchOn, override: override))
        })
    }

    func testSwitchOffLeavesTheWaitAlone() {
        for (pace, wait) in waits(switchOn: false, lowPower: true) {
            XCTAssertEqual(wait, pace.wait, "\(pace)")
        }
    }

    func testOutOfLowPowerModeLeavesTheWaitAlone() {
        for (pace, wait) in waits(switchOn: true, lowPower: false) {
            XCTAssertEqual(wait, pace.wait, "\(pace)")
        }
    }

    func testLowPowerModeCapsLaterAndNormalAtSooner() {
        let waits = waits(switchOn: true, lowPower: true)
        XCTAssertEqual(waits[.later], 600)
        XCTAssertEqual(waits[.normal], 600)
    }

    func testSoonerStaysTenMinutes() {
        XCTAssertEqual(waits(switchOn: true, lowPower: true)[.sooner], 600)
    }

    func testTheBenchStillWins() {
        for (_, wait) in waits(switchOn: true, lowPower: true, override: 42) {
            XCTAssertEqual(wait, 42)
        }
    }

    func testNonpositiveOverrideKeepsThePace() {
        XCTAssertEqual(SleepPace.normal.wait(lowPower: false, savesPower: true, override: -5), 1800)
        XCTAssertEqual(SleepPace.later.wait(lowPower: false, savesPower: true, override: 0), 7200)
    }
}
