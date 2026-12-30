import Combine
import Darwin
import XCTest
@testable import EventDelivery

@MainActor
final class DirectoryEventsTests: XCTestCase {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func wait(for check: () -> Bool) async throws {
        for _ in 0..<200 where !check() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(check())
    }

    func testAWorkerCanAbandonAnOpenedFolderBeforeItIsObserved() async throws {
        let root = try scratch()
        var pending = await Task.detached { DirectoryEvents(at: root) }.value
        weak var opened = pending?.handle
        let fd = try XCTUnwrap(opened?.fileDescriptor)
        XCTAssertEqual(fcntl(fd, F_GETFD) & FD_CLOEXEC, FD_CLOEXEC)
        pending = nil
        try await wait { opened == nil }
    }

    func testAClientOpeningAsynchronouslyRefreshesAfterRegistrationAndOnLaterChanges() async throws {
        let folder = try scratch()
        let file = folder.appendingPathComponent("prefs")
        var reads: [Data] = []
        let watch = DirectoryEvents.refreshes(at: folder).sink {
            XCTAssertTrue(Thread.isMainThread)
            if let value = try? Data(contentsOf: file) { reads.append(value) }
        }
        defer { watch.cancel() }
        try Data([1]).write(to: file, options: .atomic)
        try await wait { reads.contains(Data([1])) }
        try Data([2]).write(to: file, options: .atomic)
        try await wait { reads.contains(Data([2])) }
    }

    func testOneSubscriberCanStopWithoutClosingAnotherSubscribersHandle() async throws {
        let root = try scratch()
        var pending = await Task.detached { DirectoryEvents(at: root) }.value
        weak var opened = pending?.handle
        var first = [DirectoryEvents.Change]()
        var second = [DirectoryEvents.Change]()
        let a = try XCTUnwrap(pending).changes.sink { first.append($0) }
        let b = try XCTUnwrap(pending).changes.sink { second.append($0) }
        pending = nil
        XCTAssertNotNil(opened)
        try Data().write(to: root.appendingPathComponent("one"))
        try await wait { first.contains(.contents) && second.contains(.contents) }
        a.cancel()
        let stopped = first
        let before = second.count
        try Data().write(to: root.appendingPathComponent("two"))
        try await wait { second.count > before }
        XCTAssertEqual(first, stopped)
        XCTAssertNotNil(opened)
        b.cancel()
        try await wait { opened == nil }
    }

    func testMovingOneDirectoryNotifiesOnlyThatOwnerAndCanCancelDuringDelivery() async throws {
        let parent = try scratch()
        let path = parent.appendingPathComponent("old")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let other = try scratch()
        let untouched = try XCTUnwrap(DirectoryEvents(at: other)).changes.sink { _ in XCTFail("Unrelated directory") }
        defer { untouched.cancel() }
        var token: AnyCancellable?
        var moved = false
        token = try XCTUnwrap(DirectoryEvents(at: path)).changes.sink { event in
            if event == .relocated {
                moved = true
                token?.cancel()
                token = nil
            }
        }
        defer { token?.cancel() }
        try FileManager.default.moveItem(at: path, to: parent.appendingPathComponent("new"))
        try await wait { moved }
        XCTAssertNil(token)
    }

    func testAFileOrMissingPathCannotBecomeADirectoryWatch() throws {
        let file = try scratch().appendingPathComponent("file")
        XCTAssertNil(DirectoryEvents(at: file))
        try Data().write(to: file)
        XCTAssertNil(DirectoryEvents(at: file))
    }
}
