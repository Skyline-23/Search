import AppKit
import Combine
import UniformTypeIdentifiers

extension Browser {
    var importRecords: ImportRecords { fileTransfers.records }

    /// Another browser's bookmarks, folders and all — one profile's, or
    /// every profile's when nil — and, behind them, the icons it had for
    /// those sites, so the menu wears them from the start instead of a
    /// letter each. Returns how many pages came over, and how many were
    /// here already. `replacing`: what came from this browser before —
    /// as recorded, nothing guessed — is taken out first, and these come
    /// fresh in its place.
    ///
    /// Only when every profile read cleanly: a file that didn't read is not
    /// an empty browser, and taking out what came before for it lost
    /// bookmarks for good (#375). Then what came before stays, what could be
    /// read is added as usual, and `kept` says so.
    @discardableResult
    func takeBookmarks(from source: ImportSource, profile: String? = nil, replacing: Bool = false) async
        -> (added: Int, already: Int, kept: Bool) {
        let store = bookmarks
        let read = await withCheckedContinuation { reply in
            DispatchQueue.global(qos: .userInitiated).async {
                let found = source.bookmarkRead(profile: profile)
                reply.resume(returning: (nodes: found.nodes, complete: found.complete,
                                         urls: Bookmarks.urls(found.nodes), count: Bookmarks.count(found.nodes)))
            }
        }
        let records = importRecords
        let replace = replacing && read.complete
        let result: (added: Int, already: Int, ids: [Bookmark.ID])
        do {
            result = try await store.takeNoting(read.nodes, from: source.name) {
                replace ? records.of(source.name)?.bookmarkIDs ?? [] : []
            }
        } catch {
            return (0, 0, true)
        }
        let count = result.added, already = result.already
        let kept = replacing && !read.complete && records.of(source.name)?.bookmarkIDs.isEmpty == false
        records.note(source.name, bookmarks: result.ids, bookmarks: count, replacing: replace)
        announce(
            kept ? "Couldn't read all of \(source.name)'s bookmarks: what came from it before was kept"
                : read.count == 0 ? "No bookmarks in \(source.name)"
                : count == 0 ? "The bookmarks from \(source.name) were all here already"
                : already == 0 ? "\(count) bookmarks from \(source.name)"
                : "\(count) new bookmarks from \(source.name), \(already) already here"
        )
        let urls = read.urls
        DispatchQueue.global(qos: .utility).async { [cache = pageServices.display.icons] in
            let icons = source.icons(profile: profile, for: urls)
            Task { @MainActor in
                for (host, data) in icons {
                    guard !store.retired else { return }
                    await cache.adopt(data, for: host)
                }
                self.objectWillChange.send()
            }
        }
        return (count, already, kept)
    }

    /// Bring Things Over, in a tab, open while set: the browser it starts
    /// on by name, or "" for the first one found.
    var bringingIn: String? {
        get { pageTab(.importing).map { $0.page?.detail ?? "" } }
        set {
            if let newValue { show(InternalPage(.importing, newValue)) } else { putAway(.importing) }
        }
    }
    struct FileImportJob: Identifiable {
        let id: UUID
        let filename: String
        var message: String
        var completed = 0
        var total: Int?
        var cancelling = false
    }

    func cancelFileImport() {
        guard fileImport != nil else { return }
        fileImport?.cancelling = true
        fileImport?.message = "Cancelling…"
        fileImportControl?.cancel()
    }

    func takePasswords(from source: ImportSource, profile: String?) async -> Result<PasswordImport.Receipt, Error> {
        let library = signIn.library
        let outcome = await signIn.importer.run(from: source, profile: profile, to: library)
        if case .success(let receipt) = outcome {
            library.exclude(receipt.never)
            importRecords.note(source.name, passwords: receipt.kept)
            if !retired { passwordList.changed() }
        }
        return outcome
    }

    func took(_ outcome: Result<PasswordImport.Receipt, Error>, from name: String) {
        switch outcome {
        case .success(let found):
            let kept = found.kept
            let locked = found.undecrypted > 0 ? " (\(found.undecrypted) couldn't be decrypted)" : ""
            announce((kept == 0 ? "Nothing new in \(name)" : "\(kept) passwords from \(name)") + locked)
        case .failure(Chromium.Trouble.noPassphrase):
            announce("\(name) didn't give up its keychain key")
        case .failure(Mozilla.Trouble.primaryPassword):
            announce("\(name) has a primary password — export your passwords from it (Settings › Passwords › ⋯ › Export) and bring in the CSV file")
        case .failure:
            announce("Nothing readable in \(name)")
        }
    }

    /// Pin the destination before asking another browser for its file.
    /// Changing space or deleting a profile during that read must never
    /// redirect an import to a different store.
    func takePlaces(from source: ImportSource, profile: String? = nil) async -> Int {
        let history = profileStores.mainHistory()
        let importer = fileTransfers.history
        let places = await withCheckedContinuation { reply in
            DispatchQueue.global(qos: .userInitiated).async {
                reply.resume(returning: source.places(profile: profile))
            }
        }
        let count = await importer.apply(places, to: history)
        if !history.retired { importRecords.note(source.name, places: count) }
        return count
    }

    /// Something another browser exported: a bookmarks page, a passwords
    /// file, or Safari's own export (see ImportFile). Read once, never copied.
    ///
    /// `replacing`: Replace Bookmarks… beside File… in Bring Things Over, the
    /// way back of File › Export Bookmarks… after the file was tidied with
    /// another tool: its bookmarks take the place of these rather than
    /// joining them. A command of its own, not a tick box in the panel: the
    /// open panel runs in another process, and a control put in it there
    /// could be neither seen nor ticked.
    func importFile(replacing: Bool = false) {
        guard fileImport == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = !replacing
        panel.allowsMultipleSelection = false
        if replacing {
            panel.allowedContentTypes = [.html]
            panel.prompt = "Replace"
            panel.message = "A bookmarks file (.html), as File › Export Bookmarks… saves one: its bookmarks take the place of the ones here."
        } else {
            panel.allowedContentTypes = [.html, .commaSeparatedText, .plainText, .zip, .json]
            panel.prompt = "Bring In"
            panel.message = "Choose bookmarks (.html), passwords (.csv), a Safari browsing data export (.zip), or a Search spaces or settings file (.json)."
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { [weak self] in await self?.importSelectedFile(url, as: replacing ? .replaceBookmarks : .bringIn) }
    }

    enum FileSelection { case bringIn, settings, replaceBookmarks }

    func importSelectedFile(_ url: URL, as mode: FileSelection) async {
        guard !retired, fileImport == nil else { return }
        if mode != .replaceBookmarks {
            do {
                let selection: SearchArchive.Selection = mode == .settings ? .settings : .automatic
                switch try await readArchive(url, selecting: selection) {
                case .settings(let review): reviewSettings(review); return
                case .spaces(let sidebar): announce(importSpaces(sidebar)); return
                case nil where mode == .settings:
                    announce("Choose a Search settings file (.json) up to 1 MB.")
                    return
                case nil: break
                }
            } catch is CancellationError {
                if !retired { announce("Import cancelled") }
                return
            } catch {
                if !retired { announce("Couldn't import settings: \(error.localizedDescription)") }
                return
            }
        }
        guard !retired else { return }
        let result = await takeFile(url, replacing: mode == .replaceBookmarks)
        if !retired { announce(result.said) }
    }

    /// Keep the same cancellation and termination ownership as the ordinary
    /// reader, including the interval before we know what kind of file it is.
    func readArchive(_ file: URL, selecting selection: SearchArchive.Selection) async throws -> SearchArchive? {
        guard file.pathExtension.lowercased() == "json" else { return nil }
        guard let (id, _) = beginImport(file) else { throw CancellationError() }
        defer { finishImport(id) }
        let request = SearchArchive.Request(file: file, selection: selection)
        let archive = try await fileTransfers.imports.read(request, for: id)
        guard !retired, fileImport?.id == id else { throw CancellationError() }
        return archive
    }

    private func beginImport(_ file: URL) -> (UUID, ImportFile.Control)? {
        guard !retired, fileImport == nil else { return nil }
        let id = UUID()
        let control = ImportFile.Control()
        guard fileTransfers.imports.start(id, control: control) else { return nil }
        fileImport = FileImportJob(id: id, filename: file.lastPathComponent, message: "Reading…")
        fileImportControl = control
        return (id, control)
    }

    private func finishImport(_ id: UUID) {
        fileTransfers.imports.finish(id)
        if fileImport?.id == id { fileImport = nil; fileImportControl = nil }
    }

    /// Asked before a file's bookmarks take the place of these: what goes
    /// is everything here, so the counts are given, to catch the wrong
    /// file being chosen.
    private func confirmReplacing(_ incoming: Int, _ current: Int, dropped: Int) -> Bool {
        func count(_ n: Int) -> String { n == 1 ? "1 bookmark" : "\(n.formatted()) bookmarks" }
        let profiles = profileStores.profiles
        let alert = NSAlert()
        alert.messageText = profiles.several
            ? "Replace the \(count(current)) in \(profiles.profile(profileID).name) with the \(count(incoming)) in the file?"
            : "Replace your \(count(current)) with the \(count(incoming)) in the file?"
        alert.informativeText = Browser.replacingDetail(dropped: dropped)
        alert.addButton(withTitle: "Replace").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// The file's bookmarks, history and passwords, taken in as a browser's
    /// are: bookmarks merged without doubles, history counted once. Says
    /// what came in, and after Safari's export, that the file holds your
    /// passwords in the clear.
    struct FileTake {
        let said: String
        let bookmarks: Int
        let already: Int
        let places: Int
        let kept: Int
        let skipped: Int
        let cancelled: Bool
    }

    /// What Replace Bookmarks… says under its question: what goes, that
    /// sync takes it everywhere, and what in the file won't come.
    static func replacingDetail(dropped: Int) -> String {
        var text = "Every bookmark and folder here now goes, and the file's take their place. With sync on, your other devices get the change too. A copy of the ones here is kept in Backups; to keep one of your own, cancel and choose File › Export Bookmarks…"
        if dropped > 0 {
            text += "\n\n" + (dropped == 1
                ? "1 link in the file isn't a web address (a bookmarklet or a file, say) and won't come in."
                : "\(dropped.formatted()) links in the file aren't web addresses (bookmarklets or files, say) and won't come in.")
        }
        return text
    }

    /// Replacing an existing library requires confirmation of the counts
    /// before anything is imported. Declining leaves the library alone.
    @discardableResult
    func takeFile(_ url: URL, replacing: Bool = false) async -> FileTake {
        guard let (id, control) = beginImport(url) else {
            return FileTake(said: "An import is already running", bookmarks: 0, already: 0, places: 0,
                            kept: 0, skipped: 0, cancelled: false)
        }
        let updates = control.progress.receive(on: DispatchQueue.main).sink { [weak self] progress in
            guard let self, var job = self.fileImport, job.id == id, !job.cancelling else { return }
            job.message = progress.message
            job.completed = progress.completed
            job.total = progress.total
            self.fileImport = job
        }
        defer {
            updates.cancel()
            finishImport(id)
        }
        var added = 0, already = 0, places = 0, kept = 0, skipped = 0, replaced = 0
        var safari = false
        var failed = false
        var mergedBookmarks = false
        do {
            let found = try await fileTransfers.imports.read(url, for: id)
            safari = found.fromSafari
            let name = found.fromSafari ? "Safari" : url.deletingPathExtension().lastPathComponent
            if !found.bookmarks.isEmpty, replacing {
                guard bookmarks.isEmpty || confirmReplacing(Bookmarks.count(found.bookmarks), bookmarks.count, dropped: found.droppedBookmarks) else {
                    control.cancel()
                    throw CancellationError()
                }
                replaced = bookmarks.replace(with: found.bookmarks, from: name)
                mergedBookmarks = true
            } else if !found.bookmarks.isEmpty {
                fileImport?.message = "Merging bookmarks…"
                fileImport?.completed = 0
                fileImport?.total = nil
                let result = try await bookmarks.takeFile(found.bookmarks, from: name, control: control)
                mergedBookmarks = true
                added = result.added
                already = result.already
            }
            if !found.places.isEmpty {
                fileImport?.message = "Adding history…"
                // The profile's, as takePlaces: not a signed-out space's own.
                let history = profileStores.mainHistory()
                fileImport?.completed = 0
                fileImport?.total = found.places.count
                places = await fileTransfers.history.apply(found.places, to: history, control: control) { count in
                    fileImport?.completed = count
                }
                if history.retired { control.cancel() }
            }
            if !found.passwords.isEmpty && !control.isCancelled {
                fileImport?.message = "Saving passwords…"
                fileImport?.completed = 0
                fileImport?.total = nil
                for text in found.passwords {
                    guard !control.isCancelled else { break }
                    let result = await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async { [library = signIn.library] in
                            continuation.resume(returning: library.take(csv: text, control: control))
                        }
                    }
                    kept += result.kept
                    skipped += result.skipped
                }
            }
        } catch {
            failed = !control.isCancelled
        }
        if kept > 0 || skipped > 0 { passwordList.changed() }
        func count(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }
        var parts: [String] = []
        if mergedBookmarks, replacing {
            parts.append("\(count(replaced, "bookmark", "bookmarks")) in place of the ones before")
        }
        if added > 0 || already > 0 {
            parts.append(already == 0 ? count(added, "bookmark", "bookmarks") : "\(count(added, "new bookmark", "new bookmarks")), \(already) already here")
        }
        if places > 0 { parts.append(count(places, "place", "places")) }
        if kept > 0 || skipped > 0 {
            parts.append(skipped == 0 ? count(kept, "password", "passwords") : "\(count(kept, "password", "passwords")), \(skipped) skipped")
        }
        var said = parts.joined(separator: " · ")
        if control.isCancelled {
            said = said.isEmpty ? (mergedBookmarks ? "Import cancelled after merging bookmarks" : "Import cancelled; nothing was changed") : "Import cancelled after " + said
        }
        else if failed { said = said.isEmpty ? "That file couldn't be read" : "Import stopped after " + said }
        else if said.isEmpty { said = mergedBookmarks ? "Bookmark folders imported" : "Nothing to bring in from that file" }
        if safari, kept > 0 {
            said += " — the exported file holds your passwords in the clear: delete it now"
        }
        return FileTake(said: said, bookmarks: added + replaced, already: already, places: places, kept: kept, skipped: skipped, cancelled: control.isCancelled)
    }
}
