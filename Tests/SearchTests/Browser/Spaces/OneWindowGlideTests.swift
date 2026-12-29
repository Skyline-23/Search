import AppKit
import XCTest
@testable import Search

/// Profiles in one window: ⌃N to another profile's space switches at once,
/// then that profile's rows glide in from the side of the step, as a space
/// of the same profile's do (SpaceSwipe.arrive).
@MainActor
final class OneWindowGlideTests: WindowTestCase {
    override class func setUp() { TestWorld.enter(); super.setUp() }

    private var opened: [Browser] = []
    private var motion: Bool?

    override func setUp() {
        super.setUp()
        motion = Motion.testReduceMotion
    }

    override func tearDown() {
        // Closed as a deleted profile's are, as other tests close theirs.
        if let windows = existingTestWindows {
            for browser in opened where windows.all.contains(where: { $0 === browser }) { windows.discard(browser) }
        }
        opened = []
        Motion.testReduceMotion = motion
        super.tearDown()
    }

    private func goToAnotherProfile(reduced: Bool, back: Bool = false) throws -> Browser {
        Motion.testReduceMotion = reduced
        let made = testWindows.directory.profiles.add(named: "Glide \(reduced)")
        let prefs = testWindows.preferences
        prefs.profilesInOneWindow = true
        prefs.usesSpaces = true
        testWindows.swipes.glidesHidden = true
        // Back: from the new profile, the last, to the first's space.
        let (from, to) = back ? (made.home, Space.firstID) : (Space.firstID, made.home)
        let a = testWindows.makeWindow(record: WindowRecord(space: from))
        a.tucked = true
        testWindows.open(a, frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        opened.append(a)
        a.goToSpace(to)
        let next = try XCTUnwrap(OneWindow.head(of: a))
        opened.append(next)
        XCTAssertTrue(next !== a && next.profileID == testWindows.directory.profile(of: to) && next.spaceID == to, "switched at once")
        XCTAssertEqual(next.spaceMotion.step, back ? -1 : 1, "the profile after from the right, the one before from the left")
        return next
    }

    func testGoToAnotherProfilesSpaceSlidesItsRowsIn() throws {
        let next = try goToAnotherProfile(reduced: false)
        XCTAssertEqual(next.spaceSwipe, SpaceSwipe.page(next) * SpaceSwipe.profileGap, "a part of a page over, on the side of the step")
        let done = expectation(description: "the rows in place")
        func check() {
            if next.spaceSwipe == 0 { return done.fulfill() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { check() }
        }
        check()
        wait(for: [done], timeout: 3)
    }

    func testGoToThePreviousProfilesSpaceSlidesItsRowsInFromTheLeft() throws {
        let next = try goToAnotherProfile(reduced: false, back: true)
        XCTAssertEqual(next.spaceSwipe, -SpaceSwipe.page(next) * SpaceSwipe.profileGap)
    }

    func testGoToAnotherProfilesSpaceWithReducedMotionDoesNotSlide() throws {
        let next = try goToAnotherProfile(reduced: true)
        XCTAssertEqual(next.spaceSwipe, 0)
    }
}
