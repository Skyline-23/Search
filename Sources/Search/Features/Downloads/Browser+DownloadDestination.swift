import AppKit
import WebKit

extension Browser {
    /// Where a file goes: the downloads folder, or wherever you say when
    /// Settings says to ask. Nil when the question was cancelled. The name
    /// comes from the page, so only its last part is taken: never a path
    /// out of the folder.
    func whereToSave(_ name: String, listed: Bool) -> URL? {
        let name = Browser.fileName(name)
        guard prefs.asksWhereToSave else { return Browser.free(name, in: downloadsFolder) }
        let scope = listed ? Preferences.DownloadScope(profile: profileID, space: prefs.usesSpaces ? spaceID : nil) : nil
        let base = downloadsFolder
        let folder = prefs.downloadPanelFolder(for: scope, defaultFolder: base)
        guard let file = askWhere(name, in: folder) else { return nil }
        prefs.rememberDownload(file, for: scope, defaultFolder: base)
        return file
    }

    /// Tests stand in for macOS's Files and Folders privacy, under which
    /// Search's own check passes while WebKit's write fails (idea 1324), and
    /// for the save panel's answer: no panel comes up in a test.
    static var checksFolderForTest: ((URL) -> Bool)?
    /// Downloads refused while the question after a refusal is up.
    private static var waitingAfterRefusal: [(Browser, FetchEntry)]?
    static var picksForTest: ((String) -> URL?)?
    /// Running under XCTest: a modal save panel there would block the whole
    /// run (and could come up on someone's screen), so with no pick set the
    /// question counts as cancelled. Never true in the app.
    private static let underTests = NSClassFromString("XCTestCase") != nil

    /// Recovery from a write refusal always starts at the configured folder.
    func askWhere(_ name: String, in folder: URL? = nil) -> URL? {
        let name = Browser.fileName(name)
        if let pick = Browser.picksForTest { return pick(name) }
        if Browser.underTests { return nil }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = folder ?? downloadsFolder
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let file = panel.url else { return nil }
        return Browser.clearing(file)
    }

    /// A file picked in the save panel over one already there: the panel
    /// asked, and Replace was the answer. WebKit refuses to write over a
    /// file, so the download failed at once and a retry came back as
    /// "Photo 1 2.jpg" beside the old one (#1598). The old file goes to the
    /// Trash first, where it can still be found; if it can't go, the new one
    /// takes a free name beside it instead of failing.
    nonisolated static func clearing(
        _ file: URL,
        remove: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> URL {
        guard FileManager.default.fileExists(atPath: file.path) else { return file }
        if (try? remove(file)) != nil, !FileManager.default.fileExists(atPath: file.path) { return file }
        return free(file.lastPathComponent, in: file.deletingLastPathComponent())
    }

    /// The folders in a name an extension asked for ("photos/2026/a.jpg"),
    /// as Chrome's downloads.download makes them inside Downloads. Nothing
    /// that could climb out: an absolute path, "..", "." or an empty part
    /// leaves no folders, and the file lands in Downloads itself.
    nonisolated static func downloadFolders(_ name: String) -> [String] {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1, !name.hasPrefix("/"), !name.hasPrefix("~") else { return [] }
        let folders = Array(parts.dropLast())
        guard folders.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains(":") }) else { return [] }
        return folders
    }

    /// In those folders under Downloads, made if missing; Downloads itself
    /// if they can't be.
    func saveInside(_ folders: [String], _ name: String) -> URL? {
        let folder = folders.reduce(downloadsFolder) { $0.appendingPathComponent($1, isDirectory: true) }
        guard folder.standardizedFileURL.path.hasPrefix(downloadsFolder.standardizedFileURL.path + "/"),
              (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
        else { return Browser.free(name, in: downloadsFolder) }
        return Browser.free(name, in: folder)
    }

    static func fileName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        return ["", ".", "..", "/"].contains(last) ? "download" : shortened(last)
    }

    /// A name macOS can write: 255 UTF-16 units at most, fewer here for the
    /// " 2" a second one takes. Cut before its extension; longer, WebKit
    /// failed the download at once.
    nonisolated static func shortened(_ name: String) -> String {
        let limit = 240
        guard name.utf16.count > limit else { return name }
        let ext = (name as NSString).pathExtension
        let tail = ext.isEmpty || ext.utf16.count > 20 ? "" : "." + ext
        var stem = tail.isEmpty ? name : (name as NSString).deletingPathExtension
        while stem.utf16.count + tail.utf16.count > limit { stem.removeLast() }
        return stem + tail
    }

    /// A file written here from a page (the PDF bar's download, Save Page
    /// As…) marked as downloaded: macOS checks it when it is first opened,
    /// as any other. No address goes with it, so a private page's says no
    /// more than an ordinary one's.
    ///
    /// A download's too, with `source`: WebKit marks it, but with no app's
    /// name and as a sandboxed app's file, so macOS said "created by the app
    /// (null)" on opening it, and Get Info had no Where from (#1731). Its
    /// mark is kept, given Search's name and a web download's kind, and the
    /// address goes in Where from. Not in the mark itself: macOS keeps no
    /// address handed to it there.
    nonisolated static func markDownloaded(_ file: URL, from source: URL? = nil) {
        var file = file
        var properties = (try? file.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties ?? [:]
        properties[kLSQuarantineAgentNameKey as String] = "Search"
        properties[kLSQuarantineTypeKey as String] = kLSQuarantineTypeWebDownload as String
        var values = URLResourceValues()
        values.quarantineProperties = properties
        try? file.setResourceValues(values)
        guard let address = Keep.address(of: source),
              let list = try? PropertyListSerialization.data(fromPropertyList: [address], format: .binary, options: 0)
        else { return }
        file.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = list.withUnsafeBytes { setxattr(path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, list.count, 0, 0) }
        }
    }

    func saved(_ file: URL, from source: URL?, keepsAddress: Bool = true) {
        loot.add(Keep(name: file.lastPathComponent, from: source?.host() ?? "", path: file.path, date: Date(),
                      address: keepsAddress ? Keep.address(of: source) : nil))
        announce("Saved \(file.lastPathComponent)", file: file, symbol: "checkmark.circle.fill")
    }

    /// A download whose server hung up while you were choosing where to save
    /// it (#2767). WebKit takes the first megabyte or so and leaves the rest
    /// waiting until it has a place to write; a server that gives up on a
    /// line nobody reads closes it, and the download then failed the moment
    /// the panel did, with "The network connection was lost". Asked for once
    /// more, to the place picked, now that nothing holds it up. Not one that
    /// had got well under way: that is the line's doing, and Resume's.
    static func asksAgainAfterAnswer(_ entry: FetchEntry, _ error: Error) -> Bool {
        let error = error as NSError
        return entry.heldForAnswer && entry.canRetry && entry.completedBytes < 16 << 20
            && error.domain == NSURLErrorDomain
            && [NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut].contains(error.code)
    }

    /// A download the downloads folder refused before a byte was written
    /// (idea 1324): macOS can keep WebKit out of Downloads — "Don't Allow"
    /// at its prompt — though the check before it passed, and every download
    /// then failed at once with "Cannot create file". Asked where instead,
    /// once, as idea 860 meant to.
    static func movesAfterRefusal(_ entry: FetchEntry, _ error: Error) -> Bool {
        entry.inDefaultFolder && !entry.askedAfterRefusal && entry.completedBytes == 0
            && entry.canRetry && FetchEntry.refusedByFolder(error)
    }

    /// Into the folder picked after a refusal, the same file name asked for;
    /// that folder is kept as the downloads folder, so the next ones go there
    /// and the others that failed with it follow without asking again.
    func moveAfterRefusal(_ entry: FetchEntry) {
        guard entry.state == .failed, let refused = entry.destination?.deletingLastPathComponent() else { return }
        let target: URL
        if downloadsFolder.standardizedFileURL != refused.standardizedFileURL, Browser.canWrite(in: downloadsFolder) {
            // Not a name another download is about to write: refused together,
            // they all come here at once, before any file is made.
            let taken = Set(fetches.entries.compactMap { $0 === entry ? nil : $0.destination?.standardizedFileURL.path })
            var name = entry.retryName
            var file = Self.free(name, in: downloadsFolder)
            var n = 2
            while taken.contains(file.standardizedFileURL.path) {
                let stem = (entry.retryName as NSString).deletingPathExtension
                let ext = (entry.retryName as NSString).pathExtension
                name = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
                file = Self.free(name, in: downloadsFolder)
                n += 1
            }
            target = file
        } else {
            // One question at a time: those that fail while it is up wait
            // for its answer, and follow the folder picked.
            if Browser.waitingAfterRefusal != nil {
                Browser.waitingAfterRefusal?.append((self, entry))
                return
            }
            Browser.waitingAfterRefusal = []
            let picked = askWhere(entry.retryName)
            let waiting = Browser.waitingAfterRefusal ?? []
            Browser.waitingAfterRefusal = nil
            guard let picked else {
                announce("Download failed")
                return
            }
            keepDownloadsFolder(picked.deletingLastPathComponent(), for: refused)
            target = picked
            defer { for (browser, other) in waiting { browser.moveAfterRefusal(other) } }
        }
        entry.retryName = target.lastPathComponent
        guard let operation = fetches.beginRetry(entry, destination: { target }),
              let request = operation.request else { return }
        operation.webView.startDownload(using: request) { download in
            self.continueDownload(download, operation)
        }
    }

    /// The folder you picked in place of one that refused, kept where the
    /// refused one was set: the space's own, the profile's, or Settings'
    /// downloads folder.
    func keepDownloadsFolder(_ folder: URL, for refused: URL) {
        guard folder.standardizedFileURL != refused.standardizedFileURL,
              downloadsFolder.standardizedFileURL == refused.standardizedFileURL else { return }
        if prefs.usesSpaces, space.downloads != nil {
            setSpaceDownloads(space.id, to: folder)
        } else if profileStores.profiles.profile(profileID).downloads != nil {
            profileStores.profiles.setDownloads(profileID, to: folder)
        } else {
            prefs.downloads = folder
        }
    }

    /// Whether a file can be made in `folder`, made first if missing: tried
    /// for real with an empty file taken away at once, since a folder macOS
    /// keeps the app out of can look writable to every other question.
    nonisolated static func canWrite(in folder: URL) -> Bool {
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let probe = folder.appendingPathComponent(".search-\(UUID().uuidString)")
        guard files.createFile(atPath: probe.path, contents: nil) else { return false }
        try? files.removeItem(at: probe)
        return true
    }

    /// WebKit refuses to write over a file that is already there, so the name
    /// gains a number rather than the download quietly failing.
    nonisolated static func free(_ name: String, in folder: URL) -> URL {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            candidate = folder.appendingPathComponent(next)
            n += 1
        }
        return candidate
    }
}
