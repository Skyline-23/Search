import HistorySearch
import URLRules
import Combine
import Foundation

extension Address: HistoryAddress {}

// Where you have been, so the field can finish the address for you. Kept in one
// small file next to the app's own settings, written a moment after a visit
// rather than on every keystroke.

struct Suggestion: Identifiable, Equatable {
    /// What you could type to get here, kept reversible for completion.
    let key: String
    let title: String
    let url: URL
    let kind: Kind
    /// Set when this is a page you already have open somewhere.
    var tab: UUID?
    /// Set when that open page is a pin, for the row to say so.
    var pinned = false

    enum Kind: Equatable {
        /// A page that is open right now.
        case open
        /// Somewhere you have actually been.
        case visited
        /// One of your bookmarks, the window's profile's.
        case bookmark
        /// One of the well-known addresses the field knows from the start.
        case known
        /// Not a place at all — words, and an engine to ask.
        case search
        /// Words the engine itself suggested, from what was typed so far
        /// (Settings › General › Suggestions from your search engine).
        case suggested
        /// Words you searched a site in the field for before, read from
        /// this window's history (SiteSearch.pastSearches).
        case searched
        /// A page open on another device, through Sync with iCloud
        /// (ICloudSync.offers).
        case elsewhere
        /// Not a place either: something the app itself does.
        case command(AddressCommand)

        var isCommand: Bool { if case .command = self { return true }; return false }
        /// A page to go to, rather than words to search for or a command.
        var isPlace: Bool {
            switch self {
            case .open, .visited, .bookmark, .known, .searched, .elsewhere: return true
            case .search, .suggested, .command: return false
            }
        }
    }

    func canBePickedWhileTyping(_ typed: String, ending: String?) -> Bool {
        ending == nil && kind.isPlace && Address.url(from: typed) == nil
    }

    /// A command's row can read the same as the search for the same word
    /// ("Settings" typed with its capital), and two rows can't share a name.
    var id: String {
        if kind.isCommand { return "command " + key }
        // A tab's name can be exactly the words typed to find it, and two
        // open tabs can have the same title. A row is the tab it takes you
        // to, not those words (otherwise ForEach can draw a search twice).
        if case .open = kind, let tab { return "open " + tab.uuidString }
        if case .search = kind { return "search " + History.identity(for: url) + " " + key }
        if case .suggested = kind { return "suggested " + key }
        // By the page: the same words searched on two sites are two rows.
        if case .searched = kind { return "searched " + History.identity(for: url) }
        if case .visited = kind { return History.identity(for: url) }
        if case .bookmark = kind { return History.identity(for: url) }
        if case .elsewhere = kind { return "elsewhere " + History.identity(for: url) }
        return key
    }

    /// A command goes nowhere, but the field still needs *a* URL to carry;
    /// `take` and `submit` read the kind first and never follow this one.
    @MainActor
    static func command(_ command: AddressCommand) -> Suggestion {
        Suggestion(key: command.title, title: "", url: URL(string: "about:blank")!, kind: .command(command))
    }
}

protocol HistoryReading: Sendable {
    func read(_ file: URL) -> Data?
}

struct HistoryFile: HistoryReading {
    func read(_ file: URL) -> Data? { try? Data(contentsOf: file) }
}

/// Keep both pruning and encoding on the writer's queue.
private struct VisitSnapshot: FileSnapshot {
    let visits: [String: Visit]
    let date: Date

    func encoded() -> Data? {
        try? JSONEncoder().encode(HistoryLedger.forFile(visits, now: date))
    }
}

private struct LoadedHistory: Sendable {
    var ledger = HistoryLedger(display: Address.self)
    var cleaned = false
    var corrupt = false
}

// Quitting may need the result before the main queue gets its turn. The work
// still runs off that queue; only the final write waits for it.
private final class HistoryLoad: @unchecked Sendable {
    private let group = DispatchGroup()
    private let lock = NSLock()
    private var loaded = LoadedHistory()

    init() { group.enter() }

    func finish(_ result: LoadedHistory) {
        lock.lock()
        loaded = result
        lock.unlock()
        group.leave()
    }

    func waitUntilReady() async {
        await withCheckedContinuation { done in
            group.notify(queue: .main) { done.resume() }
        }
    }

    func result() -> LoadedHistory {
        group.wait()
        lock.lock()
        defer { lock.unlock() }
        return loaded
    }
}

@MainActor
final class History: ObservableObject {
    private(set) var ledger = HistoryLedger(display: Address.self)
    private var visits: [String: Visit] { ledger.visits }
    private var pageText: [String: PageText] { ledger.pageText }

    /// One publication after *all* the value indexes agree, including home
    /// credits, pruning, and any updates replayed after the initial read.
    private func changed() {
        listVersion.revision &+= 1
        recentCache = nil
        guard !publishingLoad else { return }
        objectWillChange.send()
        noteRecent()
    }

    /// Sent when the last few places have changed, for the History menu,
    /// once a turn at most. The menu bar is drawn from the window's changes,
    /// and passing on every change to the history — a background tab's
    /// title counting its unread mail, say — drew every window and the menu
    /// bar again for a list that was the same.
    let recentChanges = PassthroughSubject<Void, Never>()
    /// What the menu was last drawn from: which places, in order, and whether
    /// each had a title yet (an untitled one shows its address). Not the
    /// title itself: one that keeps ticking is the same list for the menu.
    private struct Shown: Equatable {
        let key: String
        let titled: Bool
    }
    private var recentShown: [Shown]?
    private var recentQueued = false
    private func noteRecent() {
        guard !recentQueued else { return }
        recentQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            recentQueued = false
            let now = recent().map { Shown(key: $0.key, titled: !$0.title.isEmpty) }
            guard now != recentShown else { return }
            recentShown = now
            recentChanges.send()
        }
    }
    /// The last few places, as the History menu lists them. The menu bar is
    /// drawn again whenever anything in the window changes — every key typed
    /// into the address field included — and sorting the whole history for
    /// it each time cost more than everything else a key press does.
    private var recentCache: [Trace]?
    /// Something in memory the file doesn't have yet.
    private var owed = false
    /// A write waiting out `save`'s pause.
    private var pausing = false
    static let mostVisits = HistoryLedger.mostVisits
    nonisolated static let cap = HistoryLedger.cap
    static let slack = HistoryLedger.slack

    /// Its file: history.json for Personal, one of its own for each other
    /// profile (see Profiles.swift).
    private let file: URL
    private let writer: FileWriter
    /// Its profile deleted: nothing more is written.
    private(set) var retired = false
    private var loading: HistoryLoad?
    private var duringLoad: [Change] = []
    private var publishingLoad = false

    private let removedPages: PassthroughSubject<URL, Never>?

    init(file: URL, writer: FileWriter, reader: any HistoryReading,
         removedPages: PassthroughSubject<URL, Never>? = nil) {
        self.file = file.standardizedFileURL
        self.writer = writer
        self.removedPages = removedPages
        load(reader)
    }

    /// Its profile deleted: emptied, its file removed, and nothing written again.
    func retire() {
        retired = true
        ledger.clear()
        changed()
        writer.remove(file)
    }

    nonisolated static func identity(for url: URL) -> String { AddressIdentity.identity(for: url) }
    nonisolated static func kept(_ url: URL) -> URL? { AddressIdentity.kept(url) }

    nonisolated static func stripped(_ address: String) -> String { AddressIdentity.stripped(address) }

    // MARK: - writing

    func record(_ url: URL, title: String, at now: Date = Date()) {
        if loading != nil { duringLoad.append(.record(url, title, now)) }
        guard ledger.record(url, title: title, at: now) else { return }
        changed()
        save()
    }

    /// Somewhere another browser has been. Counted as it was counted there,
    /// so a site visited daily for a year outranks one seen once — the day
    /// you switch, the field already knows you.
    func take(_ url: URL, title: String, count: Int, last: Date) {
        if loading != nil { duringLoad.append(.take(url, title, count, last)) }
        if ledger.take(url, title: title, count: count, last: last) { changed() }
    }

    /// A slow merge must never put back an earlier snapshot after a visit,
    /// deletion, clear, or the retirement of this particular store.
    func publish(_ snapshot: HistoryLedger, replacing version: ListVersion) -> Bool {
        guard loading == nil, !retired, listVersion == version else { return false }
        ledger = snapshot
        changed()
        save()
        return true
    }

    /// After a batch of `take`s.
    func settle() { save() }

    /// A cold file and later edits must be replayed in order. In particular,
    /// the source of a transfer must be read at its position among those
    /// edits, even when the destination is still waiting for its own file.
    private enum Change {
        case record(URL, String, Date)
        case take(URL, String, Int, Date)
        case retitle(URL, String)
        case clear
        case since(Date)
        case range(Date, Date)
        case forget(Set<String>)
        case transfer(History)
        case merge([Visit])
    }

    private func apply(_ change: Change) {
        switch change {
        case let .record(url, title, date): record(url, title: title, at: date)
        case let .take(url, title, count, last): take(url, title: title, count: count, last: last)
        case let .retitle(url, title): retitle(url, title)
        case .clear: forget()
        case .since(let date): forget(since: date)
        case let .range(start, end): forget(from: start, to: end)
        case .forget(let keys): forget(keys: keys)
        case .transfer(let destination):
            destination.afterLoad(.merge(Array(visits.values)))
        case .merge(let incoming):
            for visit in incoming {
                guard let url = URL(string: visit.url) else { continue }
                take(url, title: visit.title, count: visit.count, last: visit.last)
            }
            settle()
        }
    }

    private func afterLoad(_ change: Change) {
        guard !retired else { return }
        if loading != nil { duringLoad.append(change) } else { apply(change) }
    }

    /// Seed a new profile only after both files are read (see ProfileDirectory.seedHistories).
    func takeAll(from other: History) {
        guard self !== other else { return }
        other.afterLoad(.transfer(self))
    }

    func retitle(_ url: URL, _ title: String) {
        if loading != nil { duringLoad.append(.retitle(url, title)) }
        let key = History.identity(for: url)
        guard !title.isEmpty, let seen = visits[key], seen.title != title else { return }
        // The last few places stay worked out: only this one's title changed.
        // Unless it was a front door with no title, which the list leaves
        // out until it has one: then it may belong in it now.
        let first = seen.title.isEmpty
        let joins = first && pageText[key]?.homepage == true
        let cached = joins ? nil : recentCache
        ledger.retitle(key, to: title)
        changed()
        recentCache = cached?.map { trace in
            trace.key == key
                ? Trace(key: key, address: trace.address, title: title, url: trace.url, last: trace.last, count: trace.count)
                : trace
        }
        // Only the title a page lands with is written at once. One that keeps
        // changing after it — an inbox counting its mail — would rewrite the
        // whole file each time, so it waits for the next visit's write, or
        // for quitting.
        if first { save() } else { owed = true }
    }

    /// How far back Clear History reaches: Safari's choices (#1835), then Brave's, and a custom start.
    enum Span: String, CaseIterable, Identifiable {
        case lastHour
        case today
        case todayAndYesterday
        case lastDay
        case lastWeek
        case lastMonth
        case all
        case custom

        var id: String { rawValue }

        var title: String {
            switch self {
            case .lastHour: return "The last hour"
            case .today: return "Today"
            case .todayAndYesterday: return "Today and yesterday"
            case .lastDay: return "Last 24 hours"
            case .lastWeek: return "Last 7 days"
            case .lastMonth: return "Last 30 days"
            case .all: return "All history"
            case .custom: return "Custom…"
            }
        }

        /// The earliest moment cleared, or nil for all history or an unset custom date.
        func cutoff(now: Date = Date(), calendar: Calendar = .current, custom: Date? = nil) -> Date? {
            switch self {
            case .lastHour:
                return now.addingTimeInterval(-3600)
            case .today:
                return calendar.startOfDay(for: now)
            case .todayAndYesterday:
                let startOfToday = calendar.startOfDay(for: now)
                return calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday.addingTimeInterval(-86_400)
            case .lastDay:
                return now.addingTimeInterval(-86_400)
            case .lastWeek:
                return calendar.date(byAdding: .day, value: -7, to: now) ?? now.addingTimeInterval(-7 * 86_400)
            case .lastMonth:
                return calendar.date(byAdding: .day, value: -30, to: now) ?? now.addingTimeInterval(-30 * 86_400)
            case .all:
                return nil
            case .custom:
                return custom
            }
        }
    }

    func forget() {
        if loading != nil { duringLoad.append(.clear) }
        ledger.clear()
        changed()
        save()
    }

    /// Forgets every visit recorded at or after `cutoff` (or all visits when
    /// `cutoff` is nil), along with those pages' cached icons (#1835).
    func forget(since cutoff: Date?) {
        guard let cutoff else {
            forget()
            return
        }
        if loading != nil { duringLoad.append(.since(cutoff)) }
        removeVisits(visits.values.filter { $0.last >= cutoff })
    }

    /// A selection and a time range both remove a batch. Keep a single
    /// removal cheap, and publish once after all the indexes agree.
    /// `iconless` are hidden homes taken along: a site's "/" icon also
    /// stands for the whole site (imported, or kept from before pages),
    /// and bookmarks wear it, so it stays.
    private func removeVisits(_ doomed: [Visit], iconless: Set<String> = []) {
        guard !doomed.isEmpty else { return }
        for visit in doomed where !iconless.contains(visit.key) {
            if let url = URL(string: visit.url) { removedPages?.send(url) }
        }
        ledger.remove(Set(doomed.map(\.key)))
        changed()
        save()
    }

    struct Trace: Identifiable, Equatable, Sendable {
        let key: String
        /// A reversible address for display; `key` is the stable URL identity.
        let address: String
        let title: String
        let url: URL
        let last: Date
        let count: Int

        var id: String { key }
    }

    struct ListVersion: Equatable, Sendable {
        fileprivate let store = UUID()
        fileprivate var revision: UInt64 = 0
    }

    private(set) var listVersion = ListVersion()

    struct ListEntry: Sendable {
        let trace: Trace
        fileprivate let address: String?
        fileprivate let title: Substring?

        func matches(_ needle: String) -> Bool {
            address?.contains(needle) == true || title?.contains(needle) == true
        }
    }

    /// Copy-on-write inputs for one read. The panel keeps only the fields
    /// needed for filtering once the worker has built its index.
    struct ListSnapshot: Sendable {
        let version: ListVersion
        fileprivate let visits: [String: Visit]
        fileprivate let pageText: [String: PageText]

        func entries() -> [ListEntry] {
            everything().map { trace in
                let text = pageText[trace.key]
                return ListEntry(trace: trace, address: text?.searchable, title: text?.title)
            }
        }

        func everything(matching typed: String = "") -> [Trace] {
            let needle = typed.trimmingCharacters(in: .whitespaces).lowercased()
            return visits.values
                // Every visit to a page also credits its domain, so the address
                // field can offer the front door. Those credits have no title of
                // their own, and in a list of where you have been they are a second
                // copy of every line.
                .filter { visit in
                    !(visit.title.isEmpty && pageText[visit.key]?.homepage == true)
                }
                .filter {
                    needle.isEmpty
                        || pageText[$0.key].map { $0.searchable.contains(needle) || $0.title.contains(needle) } == true
                }
                .sorted { $0.last > $1.last }
                .compactMap { visit in
                    URL(string: visit.url).map {
                        Trace(
                            key: visit.key,
                            address: pageText[visit.key]?.address ?? visit.key,
                            title: visit.title,
                            url: $0,
                            last: visit.last,
                            count: visit.count
                        )
                    }
                }
        }
    }

    func listSnapshot() -> ListSnapshot {
        ListSnapshot(version: listVersion, visits: visits, pageText: pageText)
    }

    func everything(matching typed: String = "") -> [Trace] {
        listSnapshot().everything(matching: typed)
    }

    /// The page `everything()` lists at exactly this address, found by its
    /// key rather than by listing every page.
    func trace(at address: String) -> Trace? {
        guard let url = URL(string: address), let visit = visits[History.identity(for: url)],
              !(visit.title.isEmpty && pageText[visit.key]?.homepage == true),
              let kept = URL(string: visit.url), kept.absoluteString == address
        else { return nil }
        return Trace(key: visit.key, address: pageText[visit.key]?.address ?? visit.key, title: visit.title,
                     url: kept, last: visit.last, count: visit.count)
    }

    func forget(_ key: String) {
        forget(keys: [key])
    }

    /// The page at `address`, however it is spelled and whether or not the
    /// list shows it: a front door with no title is offered in the field all
    /// the same. By its key, so one still being read from the file goes too.
    func forget(at address: String) {
        guard let url = URL(string: address) else { return }
        forget(keys: [History.identity(for: url)])
    }

    /// Every visit from `start` to `end`, both included, in one batch: the
    /// front doors the list leaves out too, as `forget(since:)` takes them,
    /// but with the icon a bookmark may wear left.
    func forget(from start: Date, to end: Date) {
        if loading != nil { duringLoad.append(.range(start, end)) }
        let doomed = visits.values.filter { $0.last >= start && $0.last <= end }
        let keys = Set(doomed.map(\.key))
        // As in forget(keys:): not told from half a history.
        let homes = loading == nil ? unreferencedHomes(removing: keys).subtracting(keys) : []
        let hidden = doomed.filter { $0.title.isEmpty && pageText[$0.key]?.homepage == true }.map(\.key)
        removeVisits(doomed + homes.compactMap { visits[$0] }, iconless: homes.union(hidden))
    }

    /// A deep page also gave its home a visit that the History list hides.
    /// Remove that credit with the last page that could have earned it.
    /// A named home is a visit of its own. Use the full home key here:
    /// the host shown in the field folds www, schemes and ports together.
    private func unreferencedHomes(removing keys: Set<String>) -> Set<String> {
        func homeKey(_ key: String) -> String? {
            guard let url = URL(string: key), let home = HistoryLedger.homepage(of: url) else { return nil }
            return History.identity(for: home)
        }

        var candidates = Set<String>()
        var hosts = Set<String>()
        for key in keys {
            guard let text = pageText[key], !text.homepage, let home = homeKey(key),
                  visits[home]?.title.isEmpty == true else { continue }
            candidates.insert(home)
            hosts.insert(text.host)
        }
        guard !candidates.isEmpty else { return [] }
        for (key, text) in pageText where !text.homepage && hosts.contains(text.host) && !keys.contains(key) {
            if let home = homeKey(key) { candidates.remove(home) }
            if candidates.isEmpty { break }
        }
        return candidates
    }

    func forget(keys selected: Set<String>) {
        // Replay the original selection against the full history. A page
        // still on disk might be keeping the same home in the field.
        let homes = loading == nil ? unreferencedHomes(removing: selected).subtracting(selected) : []
        let keys = selected.union(homes)
        if keys.isEmpty { return }
        if loading != nil { duringLoad.append(.forget(keys)) }
        removeVisits(keys.compactMap { visits[$0] }, iconless: homes)
    }

    /// The last eight places, newest first; worked out again only once the
    /// history has changed.
    func recent() -> [Trace] {
        if let recentCache { return recentCache }
        // One pass keeping the newest eight, as `everything()` would list
        // them, rather than sorting the whole history and making a Trace of
        // every visit for the first eight of them.
        var newest: [(visit: Visit, url: URL)] = []
        for visit in visits.values where !(visit.title.isEmpty && pageText[visit.key]?.homepage == true) {
            if newest.count == 8, let last = newest.last, visit.last <= last.visit.last { continue }
            guard let url = URL(string: visit.url) else { continue }
            let at = newest.firstIndex { visit.last > $0.visit.last } ?? newest.count
            newest.insert((visit, url), at: at)
            if newest.count > 8 { newest.removeLast() }
        }
        let made = newest.map { visit, url in
            Trace(key: visit.key, address: pageText[visit.key]?.address ?? visit.key, title: visit.title,
                  url: url, last: visit.last, count: visit.count)
        }
        recentCache = made
        return made
    }

    // MARK: - reading

    /// A constant-size snapshot of the value collections used for ranking.
    func searchIndex() -> HistoryIndex {
        ledger.index(knownSites: Self.knownText)
    }

    func suggestions(for typed: String, limit: Int = 5) -> [Suggestion] {
        searchIndex().suggestions(for: typed, limit: limit).map(Suggestion.init)
    }

    func visits(to sites: [String]) -> [String: Int] {
        searchIndex().visits(to: sites)
    }

    /// What the field should draw greyed out after the caret: the rest of the
    /// best match, or nothing if it doesn't carry on from what was typed.
    func completion(for typed: String, among options: [Suggestion]) -> String? {
        guard !typed.isEmpty else { return nil }
        // One letter finishes only the top row, and only when it is the
        // front door of a site you have been to: "x" becomes x.com, as in
        // Safari and Chrome (#696). A room inside a site, a name the app
        // merely knows, or a lower row waits for a second letter.
        let single = typed.count == 1
        if single, let first = options.first?.kind, first != .visited { return nil }
        for option in single ? Array(options.prefix(1)) : options {
            for (key, target) in History.endings(of: option) {
                guard key.count >= typed.count else { continue }
                if single, key.contains("/") || key.contains("?") || key.contains("#") { continue }
                let prefix = String(key.prefix(typed.count))
                guard prefix.caseInsensitiveCompare(typed) == .orderedSame else { continue }
                let rest = String(key.dropFirst(typed.count))
                guard let completed = Address.url(from: typed + rest),
                      History.identity(for: completed) == target
                else { continue }
                return rest.isEmpty ? nil : rest
            }
        }
        return nil
    }

    /// Where Return goes once the grey ending has finished the field: the
    /// row it was finished from, at that row's own address, as a click on
    /// the row goes. "youtube" finished as youtube.com from a visit to
    /// www.youtube.com went to https://youtube.com and was sent on by the
    /// site, and YouTube then drew its page as if signed out while a click
    /// on the same row came in signed in. Nil when no row reads exactly as
    /// the field does, and the words are taken as an address as before.
    static func finishedPlace(_ completed: String, among options: [Suggestion]) -> URL? {
        let text = completed.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let places = options.filter { $0.kind != .open && $0.kind != .elsewhere && !$0.kind.isCommand && $0.tab == nil }
        // The order the ending was looked for in: history, then bookmarks.
        for option in places.filter({ $0.kind != .bookmark }) + places.filter({ $0.kind == .bookmark }) {
            for (key, target) in endings(of: option) where key.caseInsensitiveCompare(text) == .orderedSame {
                guard let typed = Address.url(from: key), identity(for: typed) == target else { continue }
                return option.url
            }
        }
        return nil
    }

    /// What a row can be finished as, and the page that has to come of it.
    /// Its address as shown; and for a www site, the name without the www,
    /// as the field always finished it: "app" still becomes apple.com, and
    /// the site sends you on to its www. Only the www is let go of: the
    /// scheme, the port and the path's case still have to come out the same.
    private static func endings(of option: Suggestion) -> [(String, String)] {
        var found = [(option.key, identity(for: option.url))]
        if option.key.lowercased().hasPrefix("www."),
           var parts = URLComponents(url: option.url, resolvingAgainstBaseURL: false),
           let host = parts.host, host.lowercased().hasPrefix("www.") {
            parts.host = String(host.dropFirst(4))
            if let bare = parts.url { found.append((String(option.key.dropFirst(4)), identity(for: bare))) }
        }
        return found
    }

    // MARK: - the file

    private func load(_ reader: any HistoryReading) {
        let job = HistoryLoad()
        loading = job
        let file = file
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            job.finish(History.read(file, reader: reader))
            DispatchQueue.main.async { [weak self] in self?.loaded(job) }
        }
    }

    nonisolated private static func read(_ file: URL, reader: any HistoryReading) -> LoadedHistory {
        var result = LoadedHistory()
        guard let data = reader.read(file) else { return result }
        guard let list = try? JSONDecoder().decode([Visit].self, from: data) else {
            result.corrupt = true
            return result
        }
        result.cleaned = result.ledger.restore(list)
        return result
    }

    private func loaded(_ job: HistoryLoad) {
        guard loading === job else { return }
        let result = job.result()
        loading = nil
        guard !retired else { duringLoad = []; return }
        if result.corrupt { Store.quarantine(file) }
        publishingLoad = true
        ledger = result.ledger
        changed()
        // Mutations are also shown as they happen; replaying them over the
        // file keeps their order, including a clear followed by a new visit.
        let pending = duringLoad
        duringLoad = []
        for change in pending { apply(change) }
        publishingLoad = false
        objectWillChange.send()
        noteRecent()
        // And written without them now, not at the next visit (Security).
        if result.cleaned || owed { save() }
    }

    /// Coalesced: a busy minute of browsing writes the file once, not thirty
    /// times, and never on the main thread.
    private func save() {
        owed = true
        guard !pausing, !retired else { return }
        pausing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.pausing = false
            self?.write(now: false)
        }
    }

    /// Quitting: whatever the file doesn't have yet — the write still waiting
    /// out `save`'s pause, a title that changed since — made before the
    /// process ends rather than never.
    func flush() {
        if let loading { loaded(loading) }
        write(now: true)
    }

    /// The file read and any intervening changes must both reach the
    /// snapshot. Let other main-actor work run while the read completes.
    func finishLoading() async {
        guard let job = loading else { return }
        await job.waitUntilReady()
        loaded(job) // Idempotent if the ordinary completion got here first.
    }

    /// Synchronous barrier for fixtures that seed a store before measuring.
    func settleLoad() {
        if let loading { loaded(loading) }
    }

    private func write(now: Bool) {
        guard loading == nil else { return }
        guard owed else { return }
        owed = false
        guard !retired else { return }
        let date = Date()
        // A cap, so the file can't grow without end. What goes is what has
        // been visited least and longest ago. Memory also keeps its newest
        // places through a session (see `prune`), so the file cuts to the cap
        // by score on its own.
        writer.write(VisitSnapshot(visits: visits, date: date), to: file, now: now)
    }

    /// Somewhere to start on the first day, before there is any history to go
    /// on. Ranked below anything actually visited, and dropped from the list
    /// the moment you have been there yourself.
    private static let known: [(String, String)] = [
        ("google.com", "Google"), ("mail.google.com", "Gmail"),
        ("drive.google.com", "Google Drive"), ("calendar.google.com", "Google Calendar"),
        ("maps.google.com", "Google Maps"), ("youtube.com", "YouTube"),
        ("github.com", "GitHub"), ("figma.com", "Figma"), ("vercel.com", "Vercel"),
        ("notion.so", "Notion"), ("linear.app", "Linear"), ("slack.com", "Slack"),
        ("discord.com", "Discord"), ("x.com", "X"), ("linkedin.com", "LinkedIn"),
        ("instagram.com", "Instagram"), ("reddit.com", "Reddit"),
        ("news.ycombinator.com", "Hacker News"), ("stackoverflow.com", "Stack Overflow"),
        ("claude.ai", "Claude"), ("chatgpt.com", "ChatGPT"),
        ("dribbble.com", "Dribbble"), ("behance.net", "Behance"),
        ("awwwards.com", "Awwwards"), ("mobbin.com", "Mobbin"),
        ("siteinspire.com", "SiteInspire"), ("are.na", "Are.na"),
        ("pinterest.com", "Pinterest"), ("framer.com", "Framer"),
        ("webflow.com", "Webflow"), ("developer.apple.com", "Apple Developer"),
        ("swift.org", "Swift"), ("npmjs.com", "npm"), ("supabase.com", "Supabase"),
        ("stripe.com", "Stripe"), ("shopify.com", "Shopify"),
        ("cloudflare.com", "Cloudflare"), ("netlify.com", "Netlify"),
        ("apple.com", "Apple"), ("spotify.com", "Spotify"), ("netflix.com", "Netflix"),
        ("wikipedia.org", "Wikipedia"), ("deepl.com", "DeepL"), ("loom.com", "Loom"),
        ("amazon.fr", "Amazon"), ("leboncoin.fr", "leboncoin"), ("lemonde.fr", "Le Monde"),
    ]

    /// The same, prepared once for the looser search.
    private static let knownText = known.map { host, title in
        HistoryIndex.KnownSite(host: host, title: title)
    }
}

extension Suggestion {
    init(_ match: HistoryMatch) {
        self.init(key: match.key, title: match.title, url: match.url,
                  kind: match.kind == .visited ? .visited : .known)
    }
}
