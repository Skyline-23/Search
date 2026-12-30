import Foundation
import XCTest
import NoWindows
@testable import Search

/// The unit tests' world: one for the whole run, in a temporary folder, and
/// gone when the run ends.
///
/// The test world is selected at launch, so every test of a run lives
/// in whichever world was asked for first — the run is one world however
/// many test classes name their own. The temporary folder is for the
/// remaining file integrations. Window fixtures create their own graph,
/// including preferences, records, pinned tabs and profile directories.
///
/// A window restoration test must finish restoring its own registry
/// before testing saves. A directory shared by unfinished restorations
/// used to double windows.json on every save.
///
/// Every test class that needs the world calls `TestWorld.enter()` in its
/// class setUp, in place of setting SEARCH_PROBE itself.
enum TestWorld {
    /// Where the run's home is: Store.folder is under it. In /tmp rather
    /// than the per-user temporary folder, whose long path would put the
    /// agent socket (Agent/agent.sock in Store.folder) past the 104 bytes a
    /// Unix socket's path can have.
    static let home = URL(fileURLWithPath: "/tmp/search-unit-\(getpid())", isDirectory: true)
    static func enter() { _ = installation }

    /// The first suite in a process installs its world exactly once.
    /// Concurrent callers cannot observe a half-configured home.
    private static let installation: Void = {
        // Never a window on the person's screen (Tests/NoWindows). Already
        // in place since the bundle loaded; named here so it stays linked.
        NoWindowsInstall()
        // Before anything reads Store: its folder is under this home, never
        // the person's own Library.
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        setenv("CFFIXED_USER_HOME", home.path, 1)
        setenv("SEARCH_PROBE", "unit-\(getpid())", 1)
        // The first Browser checks for updates. A real release arriving
        // mid-test can announce itself in the window under measurement.
        // Respect an explicit feed for tests of the updater itself.
        setenv("SEARCH_FEED", home.appendingPathComponent("appcast.json").absoluteString, 0)
        precondition(Store.testing && Store.folder.resolvingSymlinksInPath().path
                        .hasPrefix(home.resolvingSymlinksInPath().path + "/"),
                     "the unit tests' world must be in \(home.path), not \(Store.folder.path)")
        // Each registry owns its window records. Starting the production
        // scene here would attach real observers before the first fixture.
        // The observation center retains this observer until the run ends.
        XCTestObservationCenter.shared.addTestObserver(Cleanup())
    }()

    /// Fixtures own their settings in memory. A test of a real persistent
    /// domain is responsible for just the suite it created. Bundle cleanup
    /// never enumerates or unlinks anything in the user's Library.
    private final class Cleanup: NSObject, XCTestObservation {
        func testBundleDidFinish(_ testBundle: Bundle) {
            try? FileManager.default.removeItem(at: home)
        }
    }
}
