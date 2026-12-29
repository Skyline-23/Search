import Combine
import Foundation

@MainActor
protocol ActivitySource {
    func start() -> AnyCancellable
}

struct MacActivity: ActivitySource {
    let options: ProcessInfo.ActivityOptions
    let reason: String

    func start() -> AnyCancellable {
        let process = ProcessInfo.processInfo
        let activity = process.beginActivity(options: options, reason: reason)
        return AnyCancellable { process.endActivity(activity) }
    }
}

/// A call or paused PiP needs the WebContent process to remain responsive
/// behind another app (#1748). Tabs retain the activity together. The last
/// release ends it, including when WebKit tears down a tab without a callback.
@MainActor
final class ProcessActivity {
    final class Lease {
        private let token: AnyCancellable
        fileprivate init(_ token: AnyCancellable) { self.token = token }
    }

    private let source: any ActivitySource
    private weak var current: Lease?

    init(source: any ActivitySource) { self.source = source }

    var active: Bool { current != nil }

    func acquire() -> Lease {
        if let current { return current }
        let lease = Lease(source.start())
        current = lease
        return lease
    }
}
