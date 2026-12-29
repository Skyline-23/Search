import XCTest
@testable import DevToolsFull

final class RecordingScopeTests: XCTestCase {
    func testOverrideIsLocalAndACaptureKeepsOneSetOfOptions() {
        let store = DevMemoryDefaults()
        let normal = DeveloperRecordingOptions(defaults: store)
        XCTAssertTrue(normal.samples)
        XCTAssertTrue(normal.screenshots)
        XCTAssertFalse(normal.memory)
        let oneOff = DeveloperRecordingOptions(defaults: store, disableSamples: true)
        XCTAssertFalse(oneOff.samples)
        XCTAssertEqual(normal, DeveloperRecordingOptions(defaults: store))
        store.set(false, forKey: DeveloperRecordingOptions.screenshotsKey)
        XCTAssertTrue(oneOff.screenshots)
        XCTAssertFalse(DeveloperRecordingOptions(defaults: store).screenshots)
    }

    @MainActor
    func testDecodedFramesLeaveWithHistory() {
        let first = DeveloperSessionModels()
        let second = DeveloperSessionModels()
        weak var cache: DeveloperPerformanceScreenshots?
        cache = first.history.images
        XCTAssertNotNil(cache)
        XCTAssertFalse(cache === second.history.images)
        first.close()
        XCTAssertNil(cache)
    }
}
