import AppKit
import Combine
import XCTest
@testable import Search

/// A script stopped before its answer came (Ctrl-C, a shell's timeout) has
/// closed its end when the bench writes to it. Without SO_NOSIGPIPE on the
/// bench's side that write ends the process: here the whole test run,
/// anywhere else Search.
@MainActor
final class BenchClientGoneTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testTwoApplicationsCanListenAndStopIndependently() throws {
        _ = NSApplication.shared
        let a = isolatedApplication(), b = isolatedApplication()
        let left = Browsers.isolated(application: a)
        let right = Browsers.isolated(application: b)
        let first = left.makeWindow(record: WindowRecord())
        let second = right.makeWindow(record: WindowRecord())
        left.register(first)
        right.register(second)
        let one = first.automation.bench, two = second.automation.bench
        XCTAssertNotEqual(one.socket, two.socket)
        one.start(for: first)
        two.start(for: second)
        defer {
            one.stop()
            two.stop()
        }
        XCTAssertTrue(one.running)
        XCTAssertTrue(two.running)
        XCTAssertTrue(one.screens.isWatching)
        XCTAssertTrue(two.screens.isWatching)
        XCTAssertEqual(a.automation.bench.activity.active, !Store.measuring)
        a.automation.bench.approval.grant()
        XCTAssertTrue(a.automation.bench.approval.given)
        XCTAssertFalse(b.automation.bench.approval.given)
        XCTAssertNotNil(try answer(from: one.socket)["tabs"])
        one.stop()
        XCTAssertFalse(one.screens.isWatching)
        XCTAssertFalse(a.automation.bench.activity.active)
        XCTAssertEqual(b.automation.bench.activity.active, !Store.measuring)
        XCTAssertTrue(two.screens.isWatching)
        XCTAssertFalse(FileManager.default.fileExists(atPath: one.socket.path))
        XCTAssertNotNil(try answer(from: two.socket)["tabs"])
        XCTAssertTrue(two.running)
    }

    func testAScriptGoneBeforeItsAnswerLeavesTheBenchRunning() throws {
        _ = NSApplication.shared
        let windows = isolatedWindows()
        let browser = windows.makeWindow(record: WindowRecord())
        windows.register(browser)
        browser.automation.bench.start(for: browser)
        defer { browser.automation.bench.stop() }
        XCTAssertTrue(browser.automation.bench.running)

        // Gone before the bench took the connection: nothing turns the main
        // run loop, which the bench is on, in between.
        let socket = browser.automation.bench.socket
        let early = connected(to: socket)
        ask(early)
        close(early)

        // Gone after it, before the answer. Connections are taken in order:
        // once a later one has its answer, this one was taken.
        let late = connected(to: socket)
        XCTAssertNotNil(try answer(from: socket)["tabs"])
        ask(late)
        close(late)

        // The next one still gets its answer.
        XCTAssertNotNil(try answer(from: socket)["tabs"])
    }

    func testAFullBufferYieldsAndDeliversOneCompleteAnswer() async throws {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return XCTFail("socketpair") }
        let peer = pair[1]
        defer { close(peer) }
        var room = Int32(4096)
        XCTAssertEqual(setsockopt(pair[0], SOL_SOCKET, SO_SNDBUF, &room, socklen_t(MemoryLayout<Int32>.size)), 0)
        let client = try XCTUnwrap(BenchClient(fd: pair[0], screens: BenchScreens()))
        defer { client.drop() }
        var closed = 0
        let watch = client.requests.sink(receiveCompletion: { _ in closed += 1 }, receiveValue: { _ in })
        defer { watch.cancel() }
        let text = String(repeating: "한글 and a newline\n", count: 16384)
        // A fallback lets a regression that writes in a loop finish too.
        // In that case the reply has already closed the connection when it returns.
        let reader = Task.detached {
            try await Task.sleep(for: .milliseconds(100))
            var data = Data(), chunk = [UInt8](repeating: 0, count: 16384)
            while true {
                var interest = pollfd(fd: peer, events: Int16(POLLIN), revents: 0)
                guard poll(&interest, 1, 5000) > 0 else { throw POSIXError(.ETIMEDOUT) }
                let count = Darwin.read(peer, &chunk, chunk.count)
                if count == 0 { return data }
                guard count > 0 else { throw POSIXError(.ECONNRESET) }
                data.append(contentsOf: chunk[..<count])
            }
        }
        client.reply.send(["reply": text])
        XCTAssertEqual(closed, 0)
        client.reply.send(["reply": "late"])
        let bytes = try await reader.value
        client.drop()
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(bytes.filter { $0 == 0x0A }.count, 1)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertTrue(value["reply"] as? String == text)
    }

    /// What a script that waits is told.
    private func answer(from url: URL) throws -> [String: Any] {
        let fd = connected(to: url)
        defer { close(fd) }
        ask(fd)
        var said = Data()
        let until = Date().addingTimeInterval(10)
        while !said.contains(0x0A), Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = recv(fd, &chunk, chunk.count, MSG_DONTWAIT)
            if count > 0 { said.append(contentsOf: chunk[0..<count]) }
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: said) as? [String: Any])
    }

    private func connected(to url: URL) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let room = MemoryLayout.size(ofValue: address.sun_path)
        _ = withUnsafeMutablePointer(to: &address.sun_path) { sun in
            sun.withMemoryRebound(to: CChar.self, capacity: room) { strlcpy($0, url.path, room) }
        }
        let joined = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(joined, 0)
        return fd
    }

    private func ask(_ fd: Int32) {
        let request = Data("{\"do\":\"tabs\"}\n".utf8)
        XCTAssertEqual(request.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }, request.count)
    }
}
