import Combine
import WebKit

extension WKWebView {
    /// An address, or a file on this Mac. WebKit reads a file only when told
    /// which folder the page may read from, and loads nothing at all
    /// otherwise: an .html double-clicked in the Finder, once Search is the
    /// Mac's browser, opened a tab that stayed empty.
    func open(_ url: URL) {
        if url.isFileURL {
            // Its folder, for the pictures and styles beside it — unless the
            // folder is the home folder, the disk or a volume, where the
            // file alone is what was opened.
            let folder = url.deletingLastPathComponent().standardizedFileURL
            let page = WKWebView.spelledLike(folder, url)
            let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
            let tooWide = folder == home || ["/", "/Users", "/Volumes"].contains(folder.path)
                || folder.deletingLastPathComponent().path == "/Volumes"
                || WKWebView.sameItem(folder, home) || WKWebView.sameItem(folder, URL(fileURLWithPath: "/Users"))
                || WKWebView.isVolume(folder)
            loadFileURL(page, allowingReadAccessTo: tooWide ? page : WKWebView.readRoot(folder, home: home))
        } else {
            load(URLRequest(url: url))
        }
    }

    /// The page asked for in the same spelling as the folder it may read.
    /// Standardizing an existing path writes /private/tmp as /tmp (and
    /// /private/var as /var), and WebKit compares the two as text: a page at
    /// /private/tmp/… with read access to /tmp/… loaded nothing at all.
    /// The query and fragment stay as they were.
    static func spelledLike(_ folder: URL, _ page: URL) -> URL {
        guard var parts = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return page }
        parts.path = folder.appendingPathComponent(page.lastPathComponent).path
        return parts.url ?? page
    }

    /// A static site's pages in a folder of their own reach for their
    /// styles and pictures one or two folders up (lessons/one.html and
    /// ../assets/style.css), as Safari and Chrome show them (#1342): the
    /// page may read up to two folders above its own, never as far as the
    /// home folder, a folder directly in it (Documents, Desktop, Downloads,
    /// Library…), the disk, a volume or a folder at the disk's top.
    ///
    /// The folders are told apart by what they are on disk, not by how the
    /// address spells them: /System/Volumes/Data/Users/you, /users/you or a
    /// link to the home folder is the home folder too.
    static func readRoot(_ folder: URL, home: URL) -> URL {
        func spelledBroad(_ candidate: URL) -> Bool {
            let parent = candidate.deletingLastPathComponent()
            return candidate.path == home.path || parent.path == home.path || candidate.pathComponents.count <= 3
                || parent.path == "/Volumes"
        }
        func broad(_ candidate: URL) -> Bool {
            let parent = candidate.deletingLastPathComponent()
            return spelledBroad(candidate) || spelledBroad(candidate.resolvingSymlinksInPath())
                || sameItem(candidate, home) || sameItem(parent, home)
                || isVolume(candidate) || isVolume(parent)
        }
        var root = folder
        for _ in 0..<2 {
            let up = root.deletingLastPathComponent().standardizedFileURL
            guard up.path != root.path, !broad(up) else { break }
            root = up
        }
        return root
    }

    /// The same folder on disk, however each is spelled (links followed,
    /// case, the data volume's own path). False when either can't be read.
    static func sameItem(_ a: URL, _ b: URL) -> Bool {
        func id(_ url: URL) -> NSObject? {
            (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey]))?
                .fileResourceIdentifier as? NSObject
        }
        guard let first = id(a), let second = id(b) else { return false }
        return first.isEqual(second)
    }

    /// A disk or a volume itself, the data volume's /System/Volumes/Data too.
    static func isVolume(_ url: URL) -> Bool {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true
    }

    /// JavaScript run in Search's own world (see Web.world), where its page
    /// scripts are, answered the way `evaluateJavaScript` answers: the value,
    /// or nil for none or an error.
    func evaluateInSearch(_ js: String, in frame: WKFrameInfo? = nil, then: ((Any?) -> Void)? = nil) {
        evaluateJavaScript(js, in: frame, in: Web.world) { result in
            then?(try? result.get())
        }
    }

    func evaluation(_ script: String, in frame: WKFrameInfo? = nil) -> Future<Any?, Never> {
        Future { resolve in
            self.evaluateJavaScript(script, in: frame, in: Web.world) { result in
                resolve(.success(try? result.get()))
            }
        }
    }

    /// A WebKit call begins now and publishes one result. Its arguments
    /// are handed straight to WebKit and aren't stored by subscribers.
    func callResult(_ body: String, arguments: [String: Any], in frame: WKFrameInfo? = nil) -> Future<Any?, Never> {
        Future { resolve in
            self.callAsyncJavaScript(body, arguments: arguments, in: frame, in: Web.world) { result in
                resolve(.success(try? result.get()))
            }
        }
    }

    /// As `evaluateInSearch`, for a function body: `arguments` arrive as
    /// its named parameters, so what they hold is never part of the source.
    func callInSearch(_ body: String, arguments: [String: Any], in frame: WKFrameInfo? = nil, then: ((Any?) -> Void)? = nil) {
        callAsyncJavaScript(body, arguments: arguments, in: frame, in: Web.world) { result in
            then?(try? result.get())
        }
    }
}
