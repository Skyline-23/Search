import BookmarkFormat
import Foundation
import XCTest
@testable import Search

/// Exercise the app's publication paths through the local ledger, with no
/// network, real account or disk persistence. Run explicitly in Release.
@MainActor
final class SyncResponsivenessTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private enum Mode: String, Codable {
        case direct, injectedMain, worker
    }

    @MainActor
    private final class MainPreparation: BookmarkPreparing {
        func prepare(_ input: BookmarkPublication) async -> [Data] { input.parts() }
    }

    /// The first queued job can run before a scheduled publication even
    /// begins. Sample throughout, including the return to the main actor.
    @MainActor
    private final class Pulse {
        let start = DispatchTime.now().uptimeNanoseconds
        lazy var previous = start
        var longest: UInt64 = 0

        func tick() {
            let now = DispatchTime.now().uptimeNanoseconds
            longest = max(longest, now - previous)
            previous = now
        }
    }

    private struct Sample: Encodable {
        let round: Int
        let mode: Mode
        let operation: String
        let elapsedMs: Double
        let longestGapMs: Double
    }

    private func run(_ mode: Mode, round: Int, tree: [Bookmark]) async throws -> [Sample] {
        let suite = "sync-pulse-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = ICloudSyncTests.FakeMac()
        let engine = ICloudSyncTests.FakeEngine()
        let preparation: any BookmarkPreparing = mode == .injectedMain ? MainPreparation() : BookmarkWorker()
        let sync = ICloudSync(local: mac, defaults: defaults, file: nil, available: true,
                              bookmarkWorker: preparation) { owner, _ in
            engine.sync = owner
            return engine
        }
        sync.turnOn()
        defer { sync.turnOff() }
        await sync.join()
        XCTAssertTrue(sync.joined)

        mac.marks = tree
        var samples: [Sample] = []
        for operation in ["import", "unchanged", "rename"] {
            if operation == "rename" { mac.marks[0].children?[0].title = "Edited" }
            engine.saved.removeAll()
            let pulse = Pulse()
            let timer = Task { @MainActor in
                while !Task.isCancelled {
                    pulse.tick()
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
            if mode == .direct {
                sync.publish()
            } else {
                let publication = sync.requestPublication()
                XCTAssertNotNil(publication)
                await publication?.value
            }
            pulse.tick()
            timer.cancel()
            await timer.value
            samples.append(Sample(round: round, mode: mode, operation: operation,
                                  elapsedMs: Double(pulse.previous - pulse.start) / 1e6,
                                  longestGapMs: Double(pulse.longest) / 1e6))
            let records = BookmarkSync.parts(sync.ledger.values)
            XCTAssertGreaterThan(records.count, 1)
            XCTAssertEqual(try BookmarkSync.read(records), mac.marks)
            let offered = engine.saved.contains { BookmarkFormat.bookmarksPart($0) != nil }
            XCTAssertEqual(offered, operation != "unchanged")
        }
        return samples
    }

    func testPublicationGaps() async throws {
        guard let output = ProcessInfo.processInfo.environment["SEARCH_SYNC_PULSE_OUT"] else {
            throw XCTSkip("Set SEARCH_SYNC_PULSE_OUT to a JSON file to run this probe")
        }
        let tree = try benchmarkBookmarks(pageCount: 6000)
        let orders: [[Mode]] = [
            [.direct, .injectedMain, .worker], [.worker, .injectedMain, .direct],
            [.injectedMain, .worker, .direct], [.direct, .worker, .injectedMain],
            [.worker, .direct, .injectedMain], [.injectedMain, .direct, .worker]
        ]
        var samples: [Sample] = []
        for round in 0...12 {
            for mode in orders[round % orders.count] {
                let result = try await run(mode, round: round, tree: tree)
                if round > 0 { samples += result }
            }
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}
