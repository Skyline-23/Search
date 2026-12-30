import Combine
import Foundation

@MainActor
protocol SyncComputer {
    var name: String { get }
    var fingerprint: String? { get }
}

@MainActor
protocol SyncBookmarkCopies {
    func keep(_ roots: [Bookmark], lost: Int) throws
}

@MainActor
struct SyncEnvironment {
    let root: URL
    let computer: any SyncComputer
    let copies: any SyncBookmarkCopies
    let notifications: NotificationCenter
    let ticks: AnyPublisher<Void, Never>
    let folderWorker: any FolderPreparing
    let ledgerFile: CloudLedgerFile?
    let cloudAvailable: Bool
    let engines: any ICloudEngineFactory
}

/// Both transports see the same local rows. Neither a ledger nor a
/// folder identity is needed merely to construct a window.
@MainActor
final class SyncServices: DeviceSuggestions {
    private let library: SyncLibrary
    private let environment: SyncEnvironment
    let mac: MacSide

    init(library: SyncLibrary, environment: SyncEnvironment) {
        self.library = library
        self.environment = environment
        mac = MacSide(library: library, computer: environment.computer, copies: environment.copies)
    }

    private(set) lazy var folder = Sync(library: library, root: environment.root,
                                        computer: environment.computer, worker: environment.folderWorker,
                                        notifications: environment.notifications, ticks: environment.ticks)

    private(set) lazy var cloud = ICloudSync(
        local: mac, defaults: library.preferences.store, file: environment.ledgerFile,
        available: environment.cloudAvailable, mac: environment.computer.fingerprint,
        activity: activity, engines: environment.engines
    )

    var activity: ICloudActivity {
        ICloudActivity(notifications: environment.notifications,
                       edits: library.edits,
                       ticks: environment.ticks, flushes: library.willFlush)
    }

    func offers(for typed: String) -> [Suggestion] { cloud.offers(for: typed) }
}
