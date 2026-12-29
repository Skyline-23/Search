import Foundation

/// A browser can replay a safe load after a transient failure. The caller
/// must also have witnessed the original method before retrying a lost load.
public enum DNSRetryPolicy {
    /// Why a page didn't come, of the reasons worth asking again for.
    public enum Reason: Sendable { case lookup, lost, offline }

    public static func reason(_ code: Int) -> Reason? {
        switch code {
        case NSURLErrorNetworkConnectionLost: return .lost
        case NSURLErrorNotConnectedToInternet: return .offline
        default: return isLookupFailure(code) ? .lookup : nil
        }
    }

    /// The waits before each try, the first after one second.
    public static let delays: [TimeInterval] = [1, 3, 8]

    /// The site's name couldn't be looked up: WebKit's -1003 and -1006.
    public static func isLookupFailure(_ code: Int) -> Bool {
        code == NSURLErrorCannotFindHost || code == NSURLErrorDNSLookupFailed
    }

    /// The wait before the next try, when `done` have been made; nil once
    /// they are used up.
    public static func delay(after done: Int) -> TimeInterval? {
        delays.indices.contains(done) ? delays[done] : nil
    }

    /// Whether a page that failed on its lookup may be asked for again by
    /// itself. Only a plain GET of a web address, never a form sent or sent
    /// again, whatever its method: asking again would send it again. Not a
    /// name with no dot in it, which the field never takes for a site
    /// (Address.looksLikeHost) and only reaches as a link to a machine on
    /// some network. And not an address typed without a scheme that you
    /// didn't pick from the list or have finished for you (`guessed`), to a
    /// site you have never been to (`known`): "gogle.cmo" is a typo, not a
    /// site that is down.
    public static func mayRetry(_ url: URL, method: String?, form: Bool, guessed: Bool, known: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        guard let host = url.host()?.lowercased(),
              host.split(separator: ".", omittingEmptySubsequences: false).filter({ !$0.isEmpty }).count >= 2
        else { return false }
        let method = (method ?? "GET").uppercased()
        guard method == "GET" || method == "HEAD", !form else { return false }
        return !guessed || known
    }
}
