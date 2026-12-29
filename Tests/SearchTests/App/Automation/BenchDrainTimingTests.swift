import AppKit
import XCTest
@testable import Search

/// Local only. Delay one reader by a fixed interval and measure the main
/// actor's longest gap while the reply exceeds the socket buffer.
@MainActor
final class BenchDrainTimingTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testSlowReader() async throws {
        guard let output = ProcessInfo.processInfo.environment["SEARCH_DRAIN_SAMPLES"] else {
            throw XCTSkip("Set SEARCH_DRAIN_SAMPLES to measure a slow automation reader")
        }
        _ = NSApplication.shared
        let windows = isolatedWindows()
        let browser = windows.makeWindow(record: WindowRecord())
        windows.register(browser)
        let bench = browser.automation.bench
        let tab = try XCTUnwrap(browser.tabs.last)
        let size = 256 * 1024
        tab.restore(url: URL(string: "https://test.invalid/")!, title: String(repeating: "x", count: size))
        bench.start(for: browser)
        defer { bench.stop() }
        XCTAssertTrue(bench.running)
        try await Task.sleep(for: .milliseconds(100))
        var rows: [[String: Double]] = []
        for delay in [0, 300, 300, 0, 300, 300, 0, 300] {
            let fd = try connectToBench(bench.socket)
            let body = Data("{\"do\":\"tabs\"}\n".utf8)
            var maxGap: Double = 0
            let start = CACurrentMediaTime()
            XCTAssertEqual(body.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }, body.count)
            let reader = Task.detached(priority: .userInitiated) {
                try await Task.sleep(for: .milliseconds(delay))
                return try Self.received(fd)
            }
            var last = start
            while last - start < Double(delay) / 1000 + 0.1 {
                try await Task.sleep(for: .milliseconds(2))
                let now = CACurrentMediaTime()
                maxGap = max(maxGap, now - last)
                last = now
            }
            let count = try await reader.value
            XCTAssertEqual(count, size)
            rows.append(["bytes": Double(count), "readDelayMS": Double(delay), "maxGapMS": maxGap * 1000])
        }
        try JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: output))
    }

    private func connectToBench(_ url: URL) throws -> Int32 {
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
        guard joined == 0 else { close(fd); throw POSIXError(.ECONNREFUSED) }
        return fd
    }

    private nonisolated static func received(_ fd: Int32) throws -> Int {
        defer { close(fd) }
        var bytes = Data(), chunk = [UInt8](repeating: 0, count: 65536)
        while bytes.last != 0x0A {
            var interest = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&interest, 1, 5000) > 0 else { throw POSIXError(.ETIMEDOUT) }
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else { throw POSIXError(.ECONNRESET) }
            bytes.append(contentsOf: chunk[..<count])
        }
        let json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        let tabs = json?["tabs"] as? [[String: Any]]
        return tabs?.compactMap { ($0["title"] as? String)?.utf8.count }.max() ?? 0
    }
}
