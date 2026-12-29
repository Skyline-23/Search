import AppKit
import UniformTypeIdentifiers

extension Browser {
    private static var activeFileImports: [UUID: ImportFile.Control] = [:]
    private static var fileImportTerminating = false

    static func cancelAllFileImports() -> Bool {
        fileImportTerminating = true
        for control in activeFileImports.values { control.cancel() }
        return !activeFileImports.isEmpty
    }

    static var hasActiveFileImports: Bool { !activeFileImports.isEmpty }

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
    func takeBookmarks(from source: ImportSource, profile: String? = nil, replacing: Bool = false) -> (added: Int, already: Int, kept: Bool) {
        let read = source.bookmarkRead(profile: profile)
        let found = read.nodes
        var kept = false
        if replacing, let earlier = ImportRecords.of(source.name), !earlier.bookmarkIDs.isEmpty {
            if read.complete {
                bookmarks.withdraw(earlier.bookmarkIDs)
                ImportRecords.forgetBookmarks(source.name)
            } else {
                kept = true
            }
        }
        let (count, already, ids) = bookmarks.takeNoting(found, from: source.name)
        ImportRecords.note(source.name, bookmarks: ids, bookmarks: count)
        announce(
            kept ? "Couldn't read all of \(source.name)'s bookmarks: what came from it before was kept"
                : Bookmarks.count(found) == 0 ? "No bookmarks in \(source.name)"
                : count == 0 ? "The bookmarks from \(source.name) were all here already"
                : already == 0 ? "\(count) bookmarks from \(source.name)"
                : "\(count) new bookmarks from \(source.name), \(already) already here"
        )
        let urls = Bookmarks.urls(found)
        DispatchQueue.global(qos: .utility).async {
            let icons = source.icons(profile: profile, for: urls)
            Task { @MainActor in
                for (host, data) in icons { await self.webServices.icons.adopt(data, for: host) }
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

    /// What came back from another browser's store, put in the keychain,
    /// with the sites it was told never to ask about. Saving one already
    /// kept updates it, so bringing the same in again adds nothing twice.
    /// Returns how many were kept.
    func keep(_ found: Chromium.Found) -> Int {
        var kept = 0
        for login in found.logins
        where Vault.save(host: login.host, user: login.user, password: login.password, used: login.used, clear: login.clear) {
            kept += 1
        }
        var never = Vault.never
        found.never.forEach { never.insert($0) }
        Vault.never = never
        relist()
        return kept
    }

    /// The same, said as it lands.
    func took(_ outcome: Result<Chromium.Found, Error>, from name: String) {
        switch outcome {
        case .success(let found):
            let kept = keep(found)
            ImportRecords.note(name, passwords: kept)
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

    /// The other browser's history, into this one's. Off the main thread for
    /// the reading; the merge itself is a moment.
    func takePlaces(from source: ImportSource, profile: String? = nil, then done: @escaping (Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let places = source.places(profile: profile)
            DispatchQueue.main.async {
                // The profile's history, the one its first space shares,
                // whichever space is on screen: not a signed-out space's own.
                let history = self.profileStores.mainHistory()
                for place in places {
                    history.take(place.url, title: place.title, count: place.count, last: place.last)
                }
                history.settle()
                ImportRecords.note(source.name, places: places.count)
                done(places.count)
            }
        }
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
        if !replacing, takeSettingsFile(url) { return }
        // Search's own spaces file (File › Export Spaces…): its spaces.
        if !replacing, let said = takeSpacesFile(url) { announce(said); return }
        Task { announce((await takeFile(url, replacing: replacing ? { [weak self] in self?.confirmReplacing($0, $1, dropped: $2) ?? false } : nil)).said) }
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

    /// `replacing`: the file's bookmarks take the place of these, once it
    /// says yes, given how many come and how many go (asked only when
    /// there are some here to lose); a no brings nothing in.
    @discardableResult
    func takeFile(_ url: URL, replacing confirm: ((_ incoming: Int, _ current: Int, _ dropped: Int) -> Bool)? = nil) async -> FileTake {
        guard !Browser.fileImportTerminating, fileImport == nil else { return FileTake(said: "An import is already running", bookmarks: 0, already: 0, places: 0, kept: 0, skipped: 0, cancelled: false) }
        let id = UUID()
        fileImport = FileImportJob(id: id, filename: url.lastPathComponent, message: "Reading…")
        let control = ImportFile.Control { [weak self] progress in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.fileImport?.id == id, self.fileImport?.cancelling == false else { return }
                self.fileImport?.message = progress.message
                self.fileImport?.completed = progress.completed
                self.fileImport?.total = progress.total
            }
        }
        fileImportControl = control
        Browser.activeFileImports[id] = control
        defer {
            Browser.activeFileImports[id] = nil
            if fileImport?.id == id { fileImport = nil; fileImportControl = nil }
        }
        var added = 0, already = 0, places = 0, kept = 0, skipped = 0, replaced = 0
        var safari = false
        var failed = false
        var mergedBookmarks = false
        do {
            let found: ImportFile.Found = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { continuation.resume(returning: try ImportFile.read(url, control: control)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
            safari = found.fromSafari
            try control.checkCancellation()
            let name = found.fromSafari ? "Safari" : url.deletingPathExtension().lastPathComponent
            if !found.bookmarks.isEmpty, let confirm {
                guard bookmarks.isEmpty || confirm(Bookmarks.count(found.bookmarks), bookmarks.count, found.droppedBookmarks) else {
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
                for batch in stride(from: 0, to: found.places.count, by: 200) {
                    guard !control.isCancelled else { break }
                    let end = min(batch + 200, found.places.count)
                    for place in found.places[batch..<end] {
                        history.take(place.url, title: place.title, count: place.count, last: place.last)
                        places += 1
                    }
                    fileImport?.completed = places
                    fileImport?.total = found.places.count
                    await Task.yield()
                }
                if places > 0 { history.settle() }
            }
            if !found.passwords.isEmpty && !control.isCancelled {
                fileImport?.message = "Saving passwords…"
                fileImport?.completed = 0
                fileImport?.total = nil
                for text in found.passwords {
                    guard !control.isCancelled else { break }
                    let result = await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            continuation.resume(returning: Vault.take(csv: text, control: control))
                        }
                    }
                    kept += result.kept
                    skipped += result.skipped
                }
            }
        } catch {
            failed = !control.isCancelled
        }
        if kept > 0 || skipped > 0 {
            saved = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: Vault.all())
                }
            }
        }
        func count(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }
        var parts: [String] = []
        if mergedBookmarks, confirm != nil {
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
