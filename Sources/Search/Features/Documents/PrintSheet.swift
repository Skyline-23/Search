import Combine
import WebKit

/// What a page's print() is waiting on: told when the sheet has gone,
/// printed or cancelled, so WebKit can let the page's script go on. The
/// sheet's context keeps it alive until then.
@MainActor
final class PrintSheet: NSObject {
    private let closing = PassthroughSubject<Void, Never>()
    var dismissed: AnyPublisher<Void, Never> { closing.eraseToAnyPublisher() }
    private var acknowledgement: AnyCancellable?
    private let cancellations: Cancellations

    init(_ tab: Tab) {
        let cancellations = tab.printCancellations ?? Cancellations(site: Self.site(of: tab))
        tab.printCancellations = cancellations
        self.cancellations = cancellations
    }

    /// A page's print() stays suspended until this exact sheet returns.
    /// The browser can close or leave the site in the meantime. AppKit
    /// retains the bridge through contextInfo, including the WebKit reply.
    func present(_ operation: NSPrintOperation, for window: NSWindow, replyingWith reply: AnyCancellable) {
        acknowledgement = reply
        operation.runModal(
            for: window, delegate: self,
            didRun: #selector(printOperationDidRun(_:success:contextInfo:)),
            contextInfo: Unmanaged.passRetained(self).toOpaque()
        )
    }

    /// The sheets a page's print() had cancelled, by tab, on the site it
    /// was on: its origin, not its address, which the page itself can
    /// change with history.pushState between two print()s. Two cancels
    /// within ten seconds and the site asks no more, until the tab goes to
    /// another site or closes.
    final class Cancellations {
        let site: String?
        var when: [Date] = []
        init(site: String?) { self.site = site }
    }

    /// Forget the old origin even if the next site never prints. A late
    /// completion then only affects the sheet's detached state.
    static func didCommit(_ tab: Tab) {
        if let seen = tab.printCancellations, seen.site != site(of: tab) {
            tab.printCancellations = nil
        }
    }

    private static func site(of tab: Tab) -> String? {
        guard let page = tab.committed else { return nil }
        return "\(page.scheme ?? "")://\(page.host() ?? ""):\(page.port.map(String.init) ?? "")"
    }

    /// Whether this tab's site may bring the sheet up again.
    static func allows(_ tab: Tab) -> Bool {
        (tab.printCancellations?.when.count ?? 0) < 2
    }

    @objc func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        defer {
            if let contextInfo { Unmanaged<PrintSheet>.fromOpaque(contextInfo).release() }
        }
        if !success {
            let now = Date()
            cancellations.when = cancellations.when.filter { now.timeIntervalSince($0) < 10 } + [now]
        }
        closing.send(())
        closing.send(completion: .finished)
        acknowledgement = nil
    }
}
