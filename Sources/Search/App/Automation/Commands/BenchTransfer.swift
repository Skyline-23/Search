import AppKit
import Combine
import SyncModels
import WebKit

extension Bench.Invocation {
    func importData(in browser: Browser) {
        let answer = channel.send
        // Another browser's passwords, bookmarks and history, brought in
        // through the same calls the Welcome and the panels make. Only on
        // a SEARCH_PROBE run, which reads made-up profiles from its own
        // folder's Import/, never a real browser.
        guard Store.testing else { answer(["error": "import only works on a --test run"]); return }
        Task { @MainActor in
            let catalog = await browser.fileTransfers.browsers.discover()
            let found = catalog.sources
            guard let source = found.first(where: { $0.name == request["from"] as? String }) else {
                answer(["found": found.map(\.name)])
                return
            }
            // The profile used most recently unless another is named, by its
            // folder or the name the browser gives it; "all" for every one.
            let profile: String?
            switch request["profile"] as? String {
            case nil: profile = catalog.usual[source.id]
            case "all": profile = nil
            case let name?:
                guard let match = (catalog.profiles[source.id] ?? []).first(where: { $0.id == name || $0.name == name }) else {
                    answer(["error": "no profile “\(name)” in \(source.name)", "profiles": (catalog.profiles[source.id] ?? []).map(\.id)])
                    return
                }
                profile = match.id
            }
            let what = request["what"] as? [String] ?? []
            var out: [String: Any] = ["found": found.map(\.name), "profiles": (catalog.profiles[source.id] ?? []).map(\.id),
                                      "profile": profile ?? "all"]
            if what.contains("bookmarks") {
                let (added, already, kept) = await browser.takeBookmarks(from: source, profile: profile, replacing: request["replace"] as? Bool == true)
                out["bookmarks"] = ["added": added, "already": already, "kept": kept, "total": browser.bookmarks.count,
                                    "top": browser.bookmarks.roots.map(\.title)]
            }
            if what.contains("history") {
                out["places"] = await browser.takePlaces(from: source, profile: profile)
            }
            if what.contains("spaces") {
                if let sidebar = await browser.fileTransfers.browsers.sidebar(source, profile: profile) {
                    let (spaces, pins, tabs) = browser.takeArc(sidebar, from: source, profile: profile)
                    browser.importRecords.note(source.name, spaces: spaces, pinned: pins + tabs)
                    out["arc"] = ["spaces": spaces, "pins": pins, "tabs": tabs,
                                  "names": browser.spaces.map(\.name), "usesSpaces": browser.prefs.usesSpaces,
                                  "colours": browser.spaces.map(\.colour), "icons": browser.spaces.map(\.symbol),
                                  "gradients": browser.spaces.map { $0.gradient?.colours ?? [] }]
                } else {
                    out["arc"] = "no Arc sidebar"
                }
            }
            if what.contains("tabs") {
                // Its open tabs and groups, read as the sheet counts them,
                // then brought in as Bring them in does.
                let session = await browser.fileTransfers.browsers.count(source, profile: profile).preview.session
                let got = browser.takeSession(session, from: source, profile: profile)
                out["tabs"] = ["found": session.found, "read": session.tabs, "groups": session.groups.count,
                               "added": got.tabs, "pins": got.pins, "newGroups": got.groups,
                               "groupNames": browser.tabGroups.map(\.name)]
            }
            @MainActor func respond(_ result: [String: Any]) {
                var result = result
                if let record = browser.importRecords.of(source.name) {
                    result["record"] = ["bookmarks": record.bookmarks, "places": record.places, "passwords": record.passwords,
                                        "ids": record.bookmarkIDs.count]
                }
                answer(result)
            }
            guard what.contains("passwords") else { respond(out); return }
            let outcome = await browser.takePasswords(from: source, profile: profile)
            switch outcome {
            case .success(let receipt):
                out["read"] = receipt.read
                out["skipped"] = receipt.skipped
                out["undecrypted"] = receipt.undecrypted
            case .failure(let error):
                out["error"] = "\(error)"
            }
            browser.took(outcome, from: source.name)
            out["saved"] = await browser.passwordList.inventoryCount()
            respond(out)
        }
    }

    func previewImport(in browser: Browser) {
        let answer = channel.send
        // What the sheet counts as it opens, for every browser found:
        // its profiles, the one used most recently, and what that one
        // and all of them hold — through the same call the sheet makes,
        // which never asks for a key. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "import-preview only works on a --test run"]); return }
        let imports = browser.fileTransfers.browsers
        Task { @MainActor in
            let asked = imports.locations.requests?.count ?? 0
            func counts(_ preview: ImportSource.Preview) -> [String: Any] {
                ["bookmarks": preview.bookmarks, "places": preview.places, "passwords": preview.passwords,
                 "extensions": preview.extensions]
            }
            let catalog = await imports.discover()
            var found = [[String: Any]]()
            for source in catalog.sources {
                let usual = catalog.usual[source.id]
                let current = await imports.count(source, profile: usual).preview
                let all = await imports.count(source, profile: nil).preview
                found.append(["name": source.name, "can": source.canBring,
                              "profiles": (catalog.profiles[source.id] ?? []).map { ["id": $0.id, "name": $0.name] },
                              "default": usual ?? "", "counts": counts(current), "all": counts(all)])
            }
            let total = imports.locations.requests?.count ?? 0
            answer(["browsers": found, "safari": catalog.safari,
                    "keyAsked": total - asked, "keyAskedEver": total])
        }
    }

    func importFile(in browser: Browser) {
        let answer = channel.send
        // A file another browser exported, through the same call the
        // File… buttons make after their chooser. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "import-file only works on a --test run"]); return }
        guard let path = request["path"] as? String else { answer(["error": "import-file needs a path"]); return }
        Task { @MainActor in
            let took = await browser.takeFile(URL(fileURLWithPath: path))
            let count = await browser.passwordList.inventoryCount()
            answer(["said": took.said, "bookmarks": took.bookmarks, "already": took.already, "places": took.places,
                    "kept": took.kept, "skipped": took.skipped, "cancelled": took.cancelled,
                    "total": browser.bookmarks.count, "top": browser.bookmarks.roots.map(\.title), "saved": count])
        }
    }

    func exportSpaces(in browser: Browser) {
        let answer = channel.send
        // File › Export Spaces… without its panel: the file is .json or
        // a bookmarks page by its name. With no path, only the spaces as
        // they would be written. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "export-spaces only works on a --test run"]); return }
        let bundle = SpacesExport.gather(in: browser.windows)
        func respond(_ said: String? = nil) {
            var out: [String: Any] = [:]
            out["said"] = said
            out["spaces"] = (try? JSONSerialization.jsonObject(with: SpacesExport.json(bundle))) ?? [:]
            answer(out)
        }
        if let path = request["path"] as? String {
            let saved = browser.fileTransfers.exports.save(.spaces(bundle), to: URL(fileURLWithPath: path))
            Task { @MainActor in respond(await saved.value) }
        } else {
            respond()
        }
    }

    func importSpaces(in browser: Browser) {
        let answer = channel.send
        // Bring Things Over › File… given a Search spaces file.
        guard Store.testing else { answer(["error": "import-spaces-file only works on a --test run"]); return }
        guard let path = request["path"] as? String else { answer(["error": "import-spaces-file needs a path"]); return }
        Task { @MainActor in
            let archive = try? await browser.readArchive(URL(fileURLWithPath: path), selecting: .spaces)
            let said: String
            if case .spaces(let sidebar) = archive { said = browser.importSpaces(sidebar) }
            else { said = "not a spaces file" }
            answer(["said": said, "names": browser.spaces.map(\.name), "usesSpaces": browser.prefs.usesSpaces])
        }
    }

    func removeFolder(in browser: Browser) {
        let answer = channel.send
        // The bookmarks list's Remove on a top-level folder, question and
        // all: the real sheet, which `press` with "sheet" answers. Only on
        // a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "remove-folder only works on a --test run"]); return }
        guard let title = request["title"] as? String,
              let folder = browser.bookmarks.roots.first(where: { $0.isFolder && $0.title == title })
        else { answer(["error": "no top-level folder by that title"]); return }
        browser.bookmarkCommands(for: browser.bookmarks).remove(folder)
        answer(["asked": title])
    }

    func passwords(in browser: Browser) {
        let answer = channel.send
        // The passwords panel's list, narrowed as its search box would
        // narrow it, and with "remove" its Remove All… / Remove N…, which
        // `ui confirm` answers. Only on a SEARCH_PROBE run: it takes
        // passwords out of the keychain (the test world's own, by label).
        guard Store.testing else { answer(["error": "passwords only works on a --test run"]); return }
        let list = browser.passwordList
        if let filter = request["filter"] as? String { list.hunting = filter }
        Task { @MainActor in
            // "shown" only waits for work the page itself started.
            let probe = request["shown"] as? Bool == true ? nil : UUID()
            if let probe { list.appear(probe) }
            defer { if let probe { list.disappear(probe) } }
            await list.settle()
            if request["remove"] as? Bool == true { browser.forgetShown() }
            while list.forgetting { try? await Task.sleep(nanoseconds: 50_000_000) }
            await list.settle()
            answer(["count": list.count, "shown": list.sites.reduce(0) { $0 + $1.logins.count },
                    "announced": browser.announcement ?? ""])
        }
    }

    func history(in browser: Browser) {
        let answer = channel.send
        // History on a --test run: "take" puts an address in as an import
        // would, since a bench tab's visits never enter it; "forget" drops
        // one as the panel's cross does; "clear" is Clear… with "all" or a
        // space's id chosen, and "scopes" what it offers to choose from.
        // Answers with every address kept.
        guard Store.testing else { answer(["error": "history only works on a --test run"]); return }
        if let clear = request["clear"] as? String {
            guard clear == "all" || UUID(uuidString: clear) != nil else { answer(["error": "clear takes all or a space's id"]); return }
            browser.clearHistory(in: UUID(uuidString: clear))
        }
        if request["scopes"] as? Bool == true {
            answer(["scopes": browser.historyScopes.map { ["space": $0.space.uuidString, "name": $0.name] }])
            return
        }
        if let text = request["take"] as? String, let url = Address.url(from: text) {
            browser.history.take(url, title: text, count: request["count"] as? Int ?? 1, last: Date())
            browser.history.settle()
        }
        if let text = request["forget"] as? String, let url = Address.url(from: text) {
            browser.history.forget(History.identity(for: url))
        }
        answer(["history": browser.history.everything().map(\.url.absoluteString)])
    }

    func startImport(in browser: Browser) {
        let answer = channel.send
        guard Store.testing else { answer(["error": "import-file only works on a --test run"]); return }
        guard let path = request["path"] as? String else { answer(["error": "import-file needs a path"]); return }
        guard browser.fileImport == nil else { answer(["error": "import already running"]); return }
        Task { @MainActor in _ = await browser.takeFile(URL(fileURLWithPath: path)) }
        answer(["started": true])
    }

    func importStatus(in browser: Browser) {
        let answer = channel.send
        guard Store.testing else { answer(["error": "import-file only works on a --test run"]); return }
        if let job = browser.fileImport {
            answer(["running": true, "filename": job.filename, "message": job.message,
                    "completed": job.completed, "total": job.total ?? -1, "cancelling": job.cancelling])
        } else { answer(["running": false]) }
    }

    func cancelImport(in browser: Browser) {
        let answer = channel.send
        guard Store.testing else { answer(["error": "import-file only works on a --test run"]); return }
        browser.cancelFileImport()
        answer(["cancelling": browser.fileImport?.cancelling ?? false])
    }

    func cloud(in browser: Browser) {
        let answer = channel.send
        // Sync with iCloud as it stands (Tests/icloud_sync_off.py): on
        // or not, whether this build could, and whether anything is
        // running, waiting or listening. "on": asks the switch to turn
        // on, which a test run always refuses: CloudKit is never
        // reached from one. Test runs only.
        //
        // The default for a new install (SyncDefault.swift): "new", where
        // the welcome's switches start, Handoff, and "leave": true
        // leaves the welcome as Skip or Start browsing does, with its
        // switches as they start unless "sync" or "handoff" say otherwise.
        guard Store.testing else { answer(["error": "icloud only works on a --test run"]); return }
        let icloud = browser.windows.synchronization.cloud
        if request["turn"] as? String == "on" { icloud.turnOn() }
        let starts = SyncDefault.startsNow(prefs: browser.prefs, cloud: icloud)
        if request["leave"] as? Bool == true, browser.welcoming {
            SyncDefault.welcomeLeft(sync: request["sync"] as? Bool ?? starts.sync,
                                    handoff: request["handoff"] as? Bool ?? starts.handoff,
                                    prefs: browser.prefs, icloud: icloud)
            browser.prefs.welcomed = true
            browser.welcoming = false
        }
        // "entitled": the signature carries the container and CloudKit,
        // read from the process alone; nothing asks CloudKit.
        // The open tabs as this Mac's device record would carry them,
        // groups and all (idea 1093), whether or not sync is on.
        let side = browser.windows.synchronization.mac
        let pages = side.openTabs()
        let record = DeviceTabs(name: "probe", platform: "macos", at: Date(timeIntervalSinceReferenceDate: 0),
                                tabs: pages, groups: side.openGroups(for: pages))
        let published = ICloudMerge.outgoing(record, over: nil, shape: .device).map { String(decoding: $0, as: UTF8.self) } ?? ""
        answer(["published": published,
                "on": icloud.on, "available": icloud.available, "entitled": ICloudSync.entitled,
                "scheduled": icloud.isScheduled,
                "engine": icloud.engine != nil, "joined": icloud.joined, "folderSync": browser.windows.synchronization.folder.on,
                "stored": browser.defaults.object(forKey: ICloudSync.onKey) != nil,
                "file": FileManager.default.fileExists(atPath: browser.windows.journals.backups.root.appendingPathComponent("icloud.json").path),
                "summary": icloud.summary(otherwise: "off"),
                "new": SyncDefault.isNew(browser.defaults), "welcoming": browser.welcoming,
                "starts": { let now = SyncDefault.startsNow(prefs: browser.prefs, cloud: icloud); return ["sync": now.sync, "handoff": now.handoff] }(),
                "handoff": browser.prefs.handoff,
                "handoffStored": browser.defaults.object(forKey: "handoff") != nil,
                "offered": browser.window?.userActivity != nil])
    }
}
