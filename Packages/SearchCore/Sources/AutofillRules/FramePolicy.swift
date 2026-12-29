import Foundation
import URLRules

/// Inputs have no reference to a web view, frame or authorization session.
/// A missing public-suffix test must never expand a credential's scope.
public enum FramePolicy {
    public static func fits(_ rp: String, _ host: String, isSuffix: ((String) -> Bool)?) -> Bool {
        if rp == host { return true }
        let address = host.contains(":") || host.allSatisfy { $0.isNumber || $0 == "." }
        guard !address, host.hasSuffix("." + rp), rp.contains("."), let suffix = isSuffix else { return false }
        return !suffix(rp)
    }

    public static func isPage(scheme: String, host: String, port: Int, of page: URL?) -> Bool {
        guard let page, let pageScheme = page.scheme?.lowercased(), let pageHost = page.host()?.lowercased() else { return false }
        let bare = { (name: String) in name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) }
        let standard = pageScheme == "https" ? 443 : pageScheme == "http" ? 80 : 0
        return pageScheme == scheme.lowercased() && bare(pageHost) == bare(host)
            && (page.port ?? standard) == (port == 0 ? standard : port)
    }

    public static func sameOrigin(scheme: String, host: String, port: Int, as page: URL?) -> Bool {
        guard let page, let pageScheme = page.scheme?.lowercased(), let pageHost = page.host()?.lowercased(),
              !pageHost.isEmpty
        else { return false }
        let scheme = scheme.lowercased()
        func plain(_ host: String) -> String { host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) }
        func usual(_ port: Int?) -> Int {
            guard let port, port != 0 else { return 0 }
            return (scheme == "http" && port == 80) || (scheme == "https" && port == 443) ? 0 : port
        }
        return scheme == pageScheme && plain(host) == plain(pageHost) && usual(port) == usual(page.port)
    }

    /// A fresh focus message must carry a nonempty same-site ancestor
    /// chain. A subsequent native recheck uses its verified frame.
    public static func sameSiteFrame(
        scheme: String,
        host: String,
        as page: URL?,
        ancestors: [String]? = nil,
        isSuffix: ((String) -> Bool)?
    ) -> Bool {
        guard let page,
              page.scheme?.lowercased() == "https",
              scheme.lowercased() == "https",
              let pageHost = page.host()?.lowercased(), !pageHost.isEmpty,
              !host.isEmpty,
              Registrable.sameSite(host, pageHost, isSuffix: isSuffix)
        else { return false }
        if let ancestors {
            guard !ancestors.isEmpty else { return false }
            for raw in ancestors {
                guard let url = URL(string: raw),
                      url.scheme?.lowercased() == "https",
                      let ancestorHost = url.host()?.lowercased(), !ancestorHost.isEmpty,
                      Registrable.sameSite(ancestorHost, pageHost, isSuffix: isSuffix)
                else { return false }
            }
        }
        return true
    }

    public static func accountsHost(page: String, frame: String?, signInFrame: Bool) -> String {
        guard signInFrame, let frame = frame?.lowercased(), !frame.isEmpty else { return page }
        return frame
    }
}
