import Combine
import CryptoKit
import EventDelivery
import Foundation
import Security

/// Supply the protection space to the checking queue. The underlying
/// SecTrust is obtained, evaluated and inspected only on that queue.
package protocol ServerTrustSource: Sendable {
    var host: String { get }
    var serverTrust: SecTrust? { get }
}

extension URLProtectionSpace: ServerTrustSource {}

/// One question per bad certificate at a time (#2054). A page opens several
/// connections to its own site at once, and each one that meets a
/// certificate the Mac doesn't trust asks. Each asked for itself, so
/// "can't prove who it is" came back right after Go Back or Continue Anyway,
/// once for every connection still waiting. Now the first one asks; the
/// others wait on its answer, and one given a moment ago is the answer for
/// those that come just after it.
///
/// Waiting is per tab: a page only ever waits on a question asked over
/// its own tab. One held for a tab in the background (see Browser.ask)
/// never leaves the page in front loading with nothing to answer.
///
/// Continue Anyway is only ever the answer for the exact certificate shown
/// (the excuse: the site and its leaf's hash, see Dialogs.excuse). Go Back
/// is the answer for the whole site for a moment: refusing more never lets
/// anything through.
@MainActor
package final class TrustAnswers {
    package init() {}

    /// The exact site and leaf shown, only for this application lifetime.
    package var excused = Set<String>()

    private struct Question: Hashable {
        let tab: UUID
        let excuse: String
    }

    package struct Rejection: Sendable {
        package let host: String
        package let excuse: String
        package let credential: URLCredential
    }

    package struct Check: Sendable {
        package let rejection: Rejection?
        let ranOnMain: Bool
    }

    // System evaluation may wait for the network. Unrelated connections
    // must still progress in parallel, without blocking a browser window.
    private let checks = DispatchQueue(label: "Search.trust", qos: .userInitiated, attributes: .concurrent)

    package func evaluate(_ source: some ServerTrustSource) async -> Check {
        await withCheckedContinuation { continuation in
            checks.async {
                let rejection: Rejection?
                if let trust = source.serverTrust, !SecTrustEvaluateWithError(trust, nil) {
                    let host = source.host.lowercased()
                    rejection = Rejection(host: host, excuse: Self.excuse(host, trust),
                                          credential: URLCredential(trust: trust))
                } else {
                    rejection = nil
                }
                continuation.resume(returning: Check(rejection: rejection, ranOnMain: Thread.isMainThread))
            }
        }
    }

    /// A site and the SHA-256 of the leaf certificate it showed.
    nonisolated static func excuse(_ host: String, _ trust: SecTrust) -> String {
        let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        let der = leaf.map { SecCertificateCopyData($0) as Data } ?? Data()
        return host + "|" + SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// How long an answer stands for the connections that come after it.
    static let lingers: TimeInterval = 5

    private var waiting: [Question: [PageReply<Bool>]] = [:]
    private var accepted: [String: Date] = [:]
    private var refused: [String: Date] = [:]

    private static func host(of excuse: String) -> String {
        String(excuse.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    /// Only the first connection presents a question. Deliver a recent
    /// answer immediately, or keep this connection with the others waiting
    /// for the same leaf in this tab.
    package func join(_ excuse: String, tab: UUID, now: Date = Date(),
              connect: (AnyPublisher<Bool, Never>) -> AnyCancellable) -> Bool {
        let reply = PageReply(dismissed: false, connect: connect)
        if let at = refused[Self.host(of: excuse)], now.timeIntervalSince(at) < Self.lingers {
            reply.answer(false)
            return false
        }
        if let at = accepted[excuse], now.timeIntervalSince(at) < Self.lingers {
            reply.answer(true)
            return false
        }
        let question = Question(tab: tab, excuse: excuse)
        waiting[question, default: []].append(reply)
        return waiting[question]?.count == 1
    }

    /// The question for `excuse` was answered: everyone waiting on it has
    /// the answer. A no answers the site's other certificates waiting in
    /// that tab too.
    package func answer(_ excuse: String, tab: UUID, ok: Bool, now: Date = Date()) {
        let host = Self.host(of: excuse)
        var replies = waiting.removeValue(forKey: Question(tab: tab, excuse: excuse)) ?? []
        if ok {
            accepted[excuse] = now
        } else {
            refused[host] = now
            for key in waiting.keys where key.tab == tab && Self.host(of: key.excuse) == host {
                replies += waiting.removeValue(forKey: key) ?? []
            }
        }
        for reply in replies { reply.answer(ok) }
    }

    func reset() {
        let pending = waiting
        waiting = [:]
        excused = []
        accepted = [:]
        refused = [:]
        for replies in pending.values {
            for reply in replies { reply.answer(false) }
        }
    }
}
