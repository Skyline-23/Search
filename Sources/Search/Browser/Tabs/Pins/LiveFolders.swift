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

    init(library: PinLibrary, preferences: Preferences) {
        self.library = library
        self.preferences = preferences
    }

    static let every: TimeInterval = 30 * 60
    /// Folders whose last fetch failed: their tooltip says so.
    private(set) var failed: Set<UUID> = []
    /// Folders being fetched now: a second Refresh waits for the first.
    private var fetching: Set<UUID> = []
    private var refreshes: AnyCancellable?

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

    func isFetching(_ id: UUID) -> Bool { fetching.contains(id) }

    func refresh(_ id: UUID, in space: UUID) {
        guard let feed = library.folders(space).first(where: { $0.id == id })?.feed,
              fetching.insert(id).inserted else { return }
        Task {
            let result = await Feed.load(feed)
            fetching.remove(id)
            // The folder as it is now, renamed or moved meanwhile: only its
            // posts change.
            var folders = library.folders(space)
            guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
            switch result {
            case .success(let read):
                failed.remove(id)
                folders[index].items = Feed.keepingIDs(read.items, from: folders[index].items ?? [])
            case .failure:
                failed.insert(id)
            }
            library.setFolders(space, folders, from: nil, always: true)
        }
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
                    switch await Feed.load(url) {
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

    /// A session of its own that keeps nothing and sends no sign-in.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpAdditionalHeaders = [
            "Accept": "application/rss+xml, application/atom+xml, application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.5, */*;q=0.1",
        ]
        return URLSession(configuration: config)
    }()

    /// The feed at `url`, or, for a page, the feed the page points to.
    static func load(_ url: URL) async -> Result<Read, Problem> {
        switch await fetch(url) {
        case .failure(let problem): return .failure(problem)
        case .success(let data):
            if let read = parse(data, url: url) { return .success(read) }
            guard let found = discover(data, page: url), found != url else { return .failure(.notAFeed) }
            switch await fetch(found) {
            case .failure(let problem): return .failure(problem)
            case .success(let data): return parse(data, url: found).map { .success($0) } ?? .failure(.notAFeed)
            }
        }
    }

    private static func fetch(_ url: URL) async -> Result<Data, Problem> {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return .failure(.notAFeed) }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return .failure(.network) }
            if response.expectedContentLength > maxBytes { return .failure(.tooBig) }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { return .failure(.tooBig) }
            }
            return .success(data)
        } catch {
            return .failure(.network)
        }
    }
}
