import XCTest
@testable import Search

/// Local only. No Passwords helper, keychain lookup or authentication.
@MainActor
final class PairingTimingTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// Stop at the first outgoing handshake. Do not record its contents.
    private final class Stub: AppleLink {
        var onMessage: (([String: Any]) -> Void)?
        var onEnd: (() -> Void)?
        var sent = 0
        func start() throws {}
        func stop() {}
        func send(_ message: [String: Any]) throws {
            switch message["cmd"] as? Int {
            case AppleCommand.hello.rawValue:
                onMessage?(AppleMessages.hello())
            case AppleCommand.handshake.rawValue:
                sent += 1
                throw ApplePasswordsError.gone
            default:
                break
            }
        }
    }

    struct Sample: Codable {
        let iteration: Int
        let gapMs, elapsedMs, cpuMs: Double
    }

    @MainActor private final class Gap {
        var last = DispatchTime.now().uptimeNanoseconds
        var longest: UInt64 = 0

        func sample(_ time: UInt64) {
            longest = max(longest, time - last)
            last = time
        }
    }

    func testAvailabilityUntilHandshake() async throws {
        guard let path = ProcessInfo.processInfo.environment["SEARCH_PAIR_SAMPLES"] else {
            throw XCTSkip("Set SEARCH_PAIR_SAMPLES to measure the start of pairing")
        }
        var results = [Sample]()
        for iteration in -1..<12 {
            let stub = Stub()
            let connection = ApplePasswords(makeLink: { stub }, entitled: false)
            let gap = Gap()
            let watch = Task { @MainActor in
                while !Task.isCancelled {
                    gap.sample(DispatchTime.now().uptimeNanoseconds)
                    try? await Task.sleep(for: .milliseconds(1))
                }
            }
            let cpu = clock()
            let start = DispatchTime.now().uptimeNanoseconds
            gap.last = start
            await connection.connect()
            let end = DispatchTime.now().uptimeNanoseconds
            let cpuMs = 1000 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
            gap.sample(end)
            watch.cancel()
            await watch.value
            XCTAssertEqual(stub.sent, 1)
            XCTAssertEqual(connection.state, .idle)
            if iteration >= 0 {
                results.append(Sample(iteration: iteration, gapMs: Double(gap.longest) / 1e6,
                                      elapsedMs: Double(end - start) / 1e6, cpuMs: cpuMs))
            }
        }
        try JSONEncoder().encode(results).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
