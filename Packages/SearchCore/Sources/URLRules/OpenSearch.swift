import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Only the site visited can supply a learned search template. No
/// display name from the XML takes part in naming or matching the site.
public enum OpenSearch {
    /// Built-ins may include a path after the host.
    public static func bare(_ host: String) -> String {
        let first = host.split(separator: "/").first.map(String.init) ?? host
        return first.hasPrefix("www.") ? String(first.dropFirst(4)) : first
    }

    /// An address's host, without its www — a template's with its %s filled.
    public static func siteHost(_ address: String) -> String? {
        guard let url = URL(string: address.replacingOccurrences(of: "%s", with: "x")),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// `address` is on the same site as `host` — the same registrable
    /// domain, as the public suffix list has it, so foo.github.io can't name
    /// github.io — and so the words go where the page said they would.
    public static func sameSite(_ address: String, _ host: String, isSuffix: ((String) -> Bool)?) -> Bool {
        guard let other = siteHost(address) else { return false }
        let mine = bare(host)
        return other == mine
            || Registrable.domain(of: other, isSuffix: isSuffix) == Registrable.domain(of: mine, isSuffix: isSuffix)
    }

    /// An HTML GET with one query placeholder. Any other parameters
    /// must be optional so dropping them still yields a valid query.
    public static func template(in data: Data) -> String? {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), var template = reader.template else { return nil }
        template = template.replacingOccurrences(of: "{searchTerms}", with: "%s")
        // Optional parameters, {name?}, go; any other left means a value
        // this can't supply.
        template = template.replacingOccurrences(of: #"\{[^{}]*\?\}"#, with: "", options: .regularExpression)
        guard !template.contains("{"), template.components(separatedBy: "%s").count == 2 else { return nil }
        return template
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var template: String?

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            let local = element.split(separator: ":").last.map(String.init) ?? element
            if local == "Url", template == nil,
               (attributes["type"] ?? "").lowercased() == "text/html",
               (attributes["method"] ?? "get").lowercased() == "get",
               let found = attributes["template"] {
                template = found
            }
        }
    }
}
