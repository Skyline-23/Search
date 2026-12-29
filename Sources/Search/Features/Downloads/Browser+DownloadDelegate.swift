import Security
import AppKit
import WebKit

extension Browser: WKDownloadDelegate {
    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        if let twice = twice(download) {
            return answerTwice(twice, download: download) { [weak self] again in
                guard let self else { return completionHandler(nil) }
                if again {
                    self.fetches.entry(for: download)?.heldForAnswer = true
                    self.place(download, response: response, suggestedFilename: suggestedFilename, completionHandler: completionHandler)
                } else {
                    self.dropBeforePlacing(download)
                    completionHandler(nil)
                }
            }
        }
        place(download, response: response, suggestedFilename: suggestedFilename, completionHandler: completionHandler)
    }

    /// A file asked for again (idea 512, #829), before anything is written:
    /// only a new download, listed (never a private one), asked for plainly
    /// (a form's answer may be another file at the same address), with
    /// Settings' warning on and the save sheet off: that sheet already asks.
    private func twice(_ download: WKDownload) -> Fetches.Twice? {
        guard prefs.warnsDownloadingTwice, !prefs.asksWhereToSave,
              !transfers.unlisted.contains(ObjectIdentifier(download)),
              fetches.destination(for: download) == nil,
              let entry = fetches.entry(for: download),
              let request = download.originalRequest ?? entry.request,
              FetchEntry.replayable(request)
        else { return nil }
        return Fetches.twice(of: request.url, profile: profileID, besides: entry,
                             entries: fetches.entries, kept: loot.kept)
    }

    /// The probe's answer to the question, a test run having none to show:
    /// "again", "finder" or nothing (cancelled). Never set in the app.
    static var twiceAnswerForTest: String?

    /// Still coming in: Downloads, that row lit, and no second one. Already
    /// here: asked, over the page that asked for it. `go` is told whether
    /// to download it after all.
    private func answerTwice(_ twice: Fetches.Twice, download: WKDownload, go: @escaping (Bool) -> Void) {
        switch twice {
        case let .underWay(going):
            go(false)
            showDownloads()
            going.spotlit = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak going] in going?.spotlit = false }
            announce("Already downloading \(going.name)")
        case let .kept(keep):
            guard let webView = fetches.entry(for: download)?.webView ?? download.webView else { return go(true) }
            let alert = NSAlert()
            alert.messageText = "Download \u{201C}\(keep.name)\u{201D} again?"
            alert.informativeText = "It's already in \(keep.url.deletingLastPathComponent().lastPathComponent), downloaded \(keep.date.formatted(.relative(presentation: .named)))."
            alert.addButton(withTitle: "Download Again")
            alert.addButton(withTitle: "Show in Finder")
            alert.addButton(withTitle: "Cancel")
            if Store.testing, let answer = Browser.twiceAnswerForTest {
                Dialogs.askedInTest.append(alert.messageText)
                if answer == "finder" { Browser.revealedForTest.append(keep.path) }
                return go(answer == "again")
            }
            Dialogs.show(alert, over: webView) { [weak self] answer in
                if answer == .alertSecondButtonReturn { self?.loot.reveal(keep) }
                go(answer == .alertFirstButtonReturn)
            }
        }
    }

    /// Files Show in Finder would have shown, on a test run.
    static var revealedForTest: [String] = []

    /// A download let go before it had anywhere to go: no row left, nothing
    /// written, the button's circle settled.
    private func dropBeforePlacing(_ download: WKDownload) {
        forgetAsked(download)
        if let ended = fetches.destinationCancelled(download) {
            ended.owner.relinquish(download)
        } else {
            relinquish(download)
        }
    }

    private func place(
        _ download: WKDownload,
        response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let asked = Browser.takeName(&transfers.names, asked: download.originalRequest?.url, answered: response.url)
        let chosen = fetches.destination(for: download)
        let name = Browser.fileName(asked ?? suggestedFilename)
        let folders = asked.map(Browser.downloadFolders) ?? []
        let listed = !transfers.unlisted.contains(ObjectIdentifier(download))
        var file = chosen ?? (folders.isEmpty || prefs.asksWhereToSave
            ? whereToSave(name, listed: listed) : saveInside(folders, name))
        // A downloads folder Search can't write to — gone, read-only, or one
        // macOS keeps it out of (Privacy & Security › Files and Folders) —
        // failed as "Cannot create file" at zero KB. Asked where instead, as
        // with Ask where to save on: a folder picked there is one it may use.
        var askedInstead = false
        if chosen == nil, !prefs.asksWhereToSave, let to = file, !(Browser.checksFolderForTest ?? Browser.canWrite)(to.deletingLastPathComponent()) {
            file = askWhere(name)
            askedInstead = true
            if let file { keepDownloadsFolder(file.deletingLastPathComponent(), for: to.deletingLastPathComponent()) }
        }
        guard let file else {
            dropBeforePlacing(download)
            completionHandler(nil)
            return
        }
        fetches.going(download, to: file, cancel: finderCancellation(for: download))
        // A retry is numbered afresh from the name asked for, or the one you
        // gave it: never from "report 2.pdf", whose own " 2" is not its name.
        if chosen == nil { fetches.entry(for: download)?.retryName = prefs.asksWhereToSave || askedInstead ? file.lastPathComponent : name }
        if chosen == nil { fetches.entry(for: download)?.inDefaultFolder = !prefs.asksWhereToSave && !askedInstead }
        if chosen == nil, prefs.asksWhereToSave || askedInstead { fetches.entry(for: download)?.heldForAnswer = true }
        let staged = listed ? Browser.staging(download.originalRequest?.url ?? response.url, for: file) : nil
        if let staged { transfers.staged[ObjectIdentifier(download)] = staged }
        completionHandler(staged ?? file)
        announce("Downloading \(file.lastPathComponent)", symbol: "arrow.down.circle.fill")
    }

    /// Where WebKit puts a file the page made itself (a blob: address), before
    /// Search moves it to `file`. macOS can keep WebKit's process out of a
    /// folder Search may write to (idea 1324). A file from a server is then
    /// asked for again, elsewhere; the page's is often gone by then, let go
    /// the moment it was clicked, and WebKit says "cancelled", not that the
    /// folder refused. So its bytes land first where nothing refuses them.
    /// Only where the move is a rename: a folder on another disk gets the
    /// file straight from WebKit, as before.
    nonisolated static func staging(_ source: URL?, for file: URL) -> URL? {
        guard source?.scheme?.lowercased() == "blob" else { return nil }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("Search-page-file-\(UUID().uuidString)", isDirectory: true)
        func volume(_ url: URL) -> NSObject? {
            (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        }
        guard let here = volume(files.temporaryDirectory), here == volume(file.deletingLastPathComponent()),
              (try? files.createDirectory(at: folder, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])) != nil
        else { return nil }
        return folder.appendingPathComponent("file")
    }

    /// A page's own file, all of it here, moved to where it was going; asked
    /// where, once, if that folder refuses Search too. Nil when it has
    /// nowhere to go.
    private func land(_ staged: URL, at file: URL, entry: FetchEntry?) -> URL? {
        let folder = file.deletingLastPathComponent()
        // Another of the same name may have landed meanwhile.
        let target = Browser.free(file.lastPathComponent, in: folder)
        if (try? FileManager.default.moveItem(at: staged, to: target)) != nil { return target }
        guard let picked = askWhere(file.lastPathComponent),
              (try? FileManager.default.moveItem(at: staged, to: picked)) != nil else { return nil }
        if entry?.inDefaultFolder == true { keepDownloadsFolder(picked.deletingLastPathComponent(), for: folder) }
        return picked
    }

    // The name an extension's downloads.download asked for is kept
    // under the address it asked for, and a redirect answers from another,
    // so the asked one goes first.
    static func takeName(_ named: inout [URL: String], asked: URL?, answered: URL?) -> String? {
        asked.flatMap { named.removeValue(forKey: $0) } ?? answered.flatMap { named.removeValue(forKey: $0) }
    }

    // An extension's download that failed for good or whose save was
    // cancelled lets go of what it was kept under; for a blob save that key
    // is a data: address holding the whole file.
    private func forgetAsked(_ download: WKDownload) {
        guard let asked = download.originalRequest?.url else { return }
        transfers.names[asked] = nil
        if #available(macOS 15.4, *) { Extensions.of(profileID).askedDownloads[asked] = nil }
    }

    func downloadDidFinish(_ download: WKDownload) {
        let entry = fetches.entry(for: download)
        let source = download.originalRequest?.url ?? entry?.request?.url
        var file = download.progress.fileURL ?? entry?.destination
        if let staged = transfers.staged[ObjectIdentifier(download)], let going = entry?.destination {
            guard let landed = land(staged, at: going, entry: entry) else {
                entry?.askedAfterRefusal = true
                self.download(download, didFailWithError: URLError(.cannotCreateFile), resumeData: nil)
                return
            }
            file = landed
        }
        let listed = !transfers.unlisted.contains(ObjectIdentifier(download))
        let ended = fetches.finish(download, file: file)
        (ended?.owner ?? self).relinquish(download)
        guard ended != nil else { return }
        guard let file else {
            announce("Download finished", symbol: "checkmark.circle.fill")
            return
        }
        // Where it came from goes with it only where the list keeps it too:
        // never a private page's, nor one whose history was cleared.
        Browser.markDownloaded(file, from: listed && entry?.addressForgotten != true ? source : nil)
        guard listed else {
            announce("Saved \(file.lastPathComponent)", symbol: "checkmark.circle.fill")
            return
        }
        if #available(macOS 15.4, *), let asked = source,
           let id = Extensions.of(profileID).askedDownloads.removeValue(forKey: asked) {
            Extensions.of(profileID).ownDownloads[id, default: []].insert(file.path)
        }
        saved(file, from: source, keepsAddress: entry?.addressForgotten != true)
    }

    /// The download button in the bar WebKit draws over a PDF. WebKit has the
    /// file already and hands it over whole — to a delegate that answers
    /// this name, outside the public framework, and to nobody otherwise: the
    /// button did nothing at all.
    @objc(_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:)
    func webView(
        _ webView: WKWebView,
        saveDataToFile data: Data?,
        suggestedFilename: String?,
        mimeType: String?,
        originatingURL: URL?
    ) {
        let listed = webView.configuration.websiteDataStore.isPersistent && anyTab(for: webView)?.shy != true
        guard let data, let file = whereToSave(suggestedFilename ?? "", listed: listed) else { return }
        do {
            try data.write(to: file)
            Browser.markDownloaded(file)
            // A private page's file is named once and listed nowhere, as in
            // `downloadDidFinish`: the list is written to disk and outlives it.
            if listed {
                saved(file, from: originatingURL)
            } else {
                announce("Saved \(file.lastPathComponent)", symbol: "checkmark.circle.fill")
            }
        } catch {
            announce("Download failed")
        }
    }

    /// A page's own print(): the Print… item in a page's own menu, or ⌘P in
    /// an editor that keeps the key for itself (the page has it first, see
    /// `pageFirst`). WebKit hands it to a delegate that answers this name,
    /// outside the public framework, and to nobody otherwise: the button did
    /// nothing at all, and neither did ⌘P.
    ///
    /// The page waits while the sheet is up, as it does in Safari: WebKit
    /// holds its script until `done`, and draws the pages meanwhile. Only the
    /// tab in front of the window you are in may ask, one sheet at a time: a
    /// tab behind, or another window's, is answered with nothing, as Safari
    /// does. And a site that asks again each time the sheet is cancelled
    /// asks no more after the second cancel within ten seconds, until the
    /// tab goes to another site (see PrintSheet).
    @objc(_webView:printFrame:pdfFirstPageSize:completionHandler:)
    func webView(
        _ webView: WKWebView,
        printFrame frame: NSObject,
        pdfFirstPageSize: CGSize,
        completionHandler done: @escaping () -> Void
    ) {
        guard let window = webView.window, window.isKeyWindow, window.attachedSheet == nil,
              let tab = anyTab(for: webView), tab.id == activeID, !tab.isBlank,
              PrintSheet.allows(tab)
        else { done(); return }
        let sheet = PrintSheet(tab) { done() }
        Browser.printing(webView, frame: frame).runModal(
            for: window, delegate: sheet,
            didRun: #selector(PrintSheet.printOperationDidRun(_:success:contextInfo:)),
            contextInfo: Unmanaged.passRetained(sheet).toOpaque()
        )
    }

    func download(
        _ download: WKDownload,
        didFailWithError error: Error,
        resumeData: Data?
    ) {
        // One that can be resumed is still the extension's.
        if resumeData == nil { forgetAsked(download) }
        let entry = fetches.entry(for: download)
        // A private one has no row to go on in.
        let listed = !transfers.unlisted.contains(ObjectIdentifier(download))
        guard let ended = fetches.fail(download, error: error, resumeData: resumeData) else { return }
        ended.owner.relinquish(download)
        if let entry, listed, Browser.asksAgainAfterAnswer(entry, error) {
            entry.heldForAnswer = false
            DispatchQueue.main.async { [weak self] in self?.retryDownload(entry) }
            return
        }
        if let entry, Browser.movesAfterRefusal(entry, error) {
            entry.askedAfterRefusal = true
            DispatchQueue.main.async { [weak self] in self?.moveAfterRefusal(entry) }
            return
        }
        if ended.announceFailure { announce("Download failed") }
    }
}
