import ContentRules
import Combine
import WebKit

// Fonts you installed yourself, in your own style for a site (SiteStyles).
//
// Pages see only the system's fonts and web fonts (Web.systemAndWebFonts),
// so that a site can't tell people apart by the fonts on their Macs. A site
// style naming such a font would then fall back to another. The fonts it
// names, and only those, are handed to the page the style is for: from
// their files, as a page's own web fonts are, and by a script rather than an
// address, so the site's rules on where fonts come from don't refuse them.
// The page learns of a font you chose to put on it, and of no other.
protocol SiteFontCatalog: Sendable {
    func faces(_ names: Set<String>) -> [SiteFonts.Face]
}

actor SiteFonts {
    private let catalog: any SiteFontCatalog

    init(catalog: any SiteFontCatalog) { self.catalog = catalog }


    struct Face: Equatable, Sendable {
        let family: String
        let file: URL
        /// CSS's: "400", or "100 900" for a file that holds them all.
        let weight: String
        let italic: Bool
    }

    /// The most one file, and one style, may carry to a page. A Chinese or
    /// Japanese family is tens of megabytes, sent again on every load.
    nonisolated static let mostPerFile = 6_000_000
    nonisolated static let mostPerPage = 16_000_000

    @MainActor
    static func put(_ faces: [(face: Face, data: String)], on host: String, in web: WKWebView) -> Future<Void, Never> {
        let list = faces.map { ["family": $0.face.family, "weight": $0.face.weight, "italic": $0.face.italic, "data": $0.data] as [String: Any] }
        // A font install only signals completion. Keep JavaScript objects
        // in the WebKit callback even when tests wait for delivery.
        return Future { finish in
            web.callAsyncJavaScript(script, arguments: ["faces": list, "host": host], in: nil, in: Web.world) { _ in
                finish(.success(()))
            }
        }
    }

    /// Once each: a style still being written comes here on every change.
    /// Not for a page of another site come up in the meantime.
    private static let script = """
    if (!/^https?:$/.test(location.protocol) || location.hostname.toLowerCase().replace(/^www[.]/, '') !== host) return;
    const put = globalThis.__searchSiteFonts ??= new Set();
    for (const face of faces) {
      const key = [face.family, face.weight, face.italic].join('|');
      if (put.has(key)) continue;
      put.add(key);
      try {
        const bytes = Uint8Array.from(atob(face.data), letter => letter.charCodeAt(0));
        document.fonts.add(new FontFace(face.family, bytes, { weight: face.weight, style: face.italic ? 'italic' : 'normal' }));
      } catch (_) {}
    }
    """

    // MARK: - the files

    private var kept: (names: Set<String>, faces: [(face: Face, data: String)])?

    /// Serialize lookup and reading so simultaneous requests for the same
    /// families share one scan. Keep at most the most recent result.
    func loaded(for css: String) -> [(face: Face, data: String)] {
        let names = FontFamilies.named(in: css)
        guard !names.isEmpty, !Task.isCancelled else { return [] }
        if let kept, kept.names == names { return kept.faces }
        var room = Self.mostPerPage
        let faces = catalog.faces(names).compactMap { face -> (face: Face, data: String)? in
            guard !Task.isCancelled,
                  let size = try? face.file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= Self.mostPerFile, size <= room,
                  let data = try? Data(contentsOf: face.file), data.count == size else { return nil }
            // A collection holds several fonts, which a page can't tell apart.
            guard data.prefix(4) != Data("ttcf".utf8) else { return nil }
            room -= size
            return (face, data.base64EncodedString())
        }
        guard !Task.isCancelled else { return [] }
        kept = (names, faces)
        return faces
    }
}

extension SiteStyles {
    /// Use the style's site even while WebKit's URL points at the next
    /// page. Recheck the style after reading and the document in the script.
    func handFonts(for site: String?, to web: WKWebView) {
        guard let site, let css = css(on: site) else { return }
        Task { [weak self, weak web, fonts] in
            let ready = await fonts.loaded(for: css)
            guard !ready.isEmpty, let web, let self, self.css(on: site) == css else { return }
            if let page = web as? PageView, page.surface.styles !== self { return }
            _ = SiteFonts.put(ready, on: site, in: web)
        }
    }
}
