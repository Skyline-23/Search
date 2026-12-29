import Combine
import WebFeeds
import AppKit

// Live folders, as Arc's: a pin folder filled from a web feed — a blog's
// RSS, a GitHub repository's releases.atom or commits.atom — rather than by
// hand. It holds the feed's latest posts, each a line that opens its page in
// a new tab as a bookmark would; never a pin, never carried in or out.
//
// Only where pin folders are (Settings › Spaces & Pins › Folders in pinned
// rows, with Pinned rows): with the switch off nothing is fetched.
//
// Fetched when made, a little after launch, every half hour while Search
// runs, and on Refresh in the folder's menu. Each fetch is a plain request
// on a session of its own that keeps nothing: no cookies sent or taken, no
// sign-in of any space, no cache, and it gives up past a timeout or 2 MB.
// One that fails keeps the posts the folder had; its heading says so in its
// tooltip and nothing else.
//
// The feed's address and its posts are kept with the folder in
// pin-folders.json (PinFolder.feed, .items).

@MainActor
final class LiveFolders {
    private let library: PinLibrary
    private let preferences: Preferences
    let reader: any FeedLoading

    init(library: PinLibrary, preferences: Preferences, reader: any FeedLoading) {
        self.reader = reader
        self.library = library
        self.preferences = preferences
    }

    static let every: TimeInterval = 30 * 60
    /// Folders whose last fetch failed: their tooltip says so.
    private(set) var failed: Set<UUID> = []
    /// Folders being fetched now: a second Refresh waits for the first.
    private struct Refresh {
        let space: UUID
        let url: URL
        let ready: LoadGate
        let task: Task<Void, Never>
    }
    private var fetching: [UUID: Refresh] = [:]
    private var refreshes: AnyCancellable?

    deinit {
        for refresh in fetching.values { refresh.task.cancel() }
    }

    /// At launch: a first fetch once the windows are up, then every half
    /// hour.
    func start() {
        guard refreshes == nil else { return }
        let launch = Just(()).delay(for: .seconds(5), scheduler: DispatchQueue.main)
        let ticks = Timer.publish(every: Self.every, tolerance: 5 * 60, on: .main, in: .default)
            .autoconnect()
            .map { _ in () }
        refreshes = launch.merge(with: ticks).sink { [weak self] in self?.refreshAll() }
    }

    /// Every live folder of every space, while the switch is on.
    func refreshAll() {
        guard preferences.showsPinFolders else { return }
        for (space, folders) in library.allFolders {
            for folder in folders where folder.isLive { refresh(folder.id, in: space) }
        }
    }

    @discardableResult
    func refresh(_ id: UUID, in space: UUID) -> AnyPublisher<Void, Never> {
        guard let url = library.folders(space).first(where: { $0.id == id })?.feed else { return LoadGate.ready }
        if let pending = fetching[id], pending.space == space, pending.url == url {
            return pending.ready.signal
        }
        let ready = LoadGate()
        let task = Task { [weak self, reader] in
            defer { ready.open() }
            guard !Task.isCancelled else { return }
            let result = await reader.load(url)
            guard !Task.isCancelled, let self, self.fetching[id]?.ready === ready else { return }
            self.fetching[id] = nil

            // Keep edits made while the request was in flight. A replaced
            // feed, including one with the same folder ID, owns its own posts.
            var folders = self.library.folders(space)
            guard let index = folders.firstIndex(where: { $0.id == id && $0.feed == url }) else { return }
            switch result {
            case .success(let read):
                self.failed.remove(id)
                folders[index].items = Feed.keepingIDs(read.items, from: folders[index].items ?? [])
            case .failure:
                self.failed.insert(id)
            }
            self.library.setFolders(space, folders, from: nil, always: true)
        }
        let replacement = Refresh(space: space, url: url, ready: ready, task: task)
        if let previous = fetching.updateValue(replacement, forKey: id) {
            previous.task.cancel()
            previous.ready.open()
        }
        return ready.signal
    }

    /// New Live Folder: the address asked for, a feed found there, and a
    /// folder made with its name and posts. Nothing is made for an address
    /// with no feed; it says so.
    static func ask(for browser: Browser, in parent: UUID?) {
        let questions = browser.windows.questions
        let choice = questions.name("New Live Folder",
                                    detail: "A feed’s address, or a site’s that has one. Its latest posts fill the folder, kept fresh every half hour.",
                                    placeholder: "https://example.com/feed.xml", confirm: "Add")
        questions.replies.observe(choice) { answer in
            answer.sink { text in
                guard let url = Feed.address(text) else {
                    questions.tell("That isn’t a web address", detail: "A feed’s address starts with https:// or http://.")
                    return
                }
                Task {
                    switch await browser.windows.liveFolders.reader.load(url) {
                    case .success(let read):
                        browser.newLiveFolder(read, in: parent)
                    case .failure(let problem):
                        questions.tell("No feed found", detail: problem.said(url))
                    }
                }
            }
        }
    }

    /// A folder deleted: nothing more to say about it.
    func forget(_ id: UUID) {
        failed.remove(id)
        if let pending = fetching.removeValue(forKey: id) {
            pending.task.cancel()
            pending.ready.open()
        }
    }
}

extension Browser {
    /// A live folder made from a feed read, inside `parent` if one may be
    /// made there, else at the top. None from a private window, which keeps
    /// no folders (#1930).
    @discardableResult
    func newLiveFolder(_ read: Feed.Read, in parent: UUID? = nil) -> UUID? {
        guard !privateWindow else { return nil }
        var folders = pinFolders
        let parent = PinTree.canMake(in: parent, in: folders) ? parent : nil
        let made = PinFolder(id: UUID(), name: String(read.title.prefix(200)), parent: parent,
                             feed: read.feed, items: read.items)
        folders.append(made)
        objectWillChange.send()
        windows.pins.setFolders(spaceID, folders, from: self)
        return made.id
    }

    /// A post picked: its page in a new tab in front, as a bookmark opened
    /// in a new tab. The folder's line stays a line, not a pin. It came
    /// from no page, so it goes among the tabs as ⌘T's does (`loose`):
    /// with a grouped tab in front it went into that group (idea 978).
    func openFeedItem(_ item: FeedItem) {
        open(item.link, foreground: true, from: active, loose: true)
    }
}

typealias FeedItem = WebFeeds.FeedItem
typealias Feed = WebFeeds.Feed

extension Feed {
    enum Problem: Error, Equatable {
        case network, tooBig, notAFeed

        func said(_ url: URL) -> String {
            switch self {
            case .network: "\(url.host() ?? url.absoluteString) couldn’t be reached."
            case .tooBig: "What \(url.host() ?? url.absoluteString) sent is too large to be a feed."
            case .notAFeed: "There’s no RSS or Atom feed at \(url.absoluteString), nor one that page points to."
            }
        }
    }
}
