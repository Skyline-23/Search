import SyncModels
import Combine
import AppKit
import AuthenticationServices
import LocalAuthentication
import Security
import SwiftUI
import WebKit

private extension CaptureSession.Outcome {
    var report: [String: Any] {
        switch self {
        case .failure(let message): return ["error": message]
        case .copied(let result, let rect):
            return ["path": result.file?.path ?? "", "width": result.width, "height": result.height,
                    "points": [result.size.width, result.size.height], "cropped": result.cropped,
                    "rect": [rect.minX, rect.minY, rect.width, rect.height]]
        }
    }
}

// A way for a script on this Mac to drive the browser you already have open,
// in tabs of its own, without ever taking the window from you.
//
// Off unless switched on in Settings › About › Developer. On, the app listens on a Unix
// socket in its own folder — readable by this user and nobody else, and the
// other end is checked for the same uid before a word is read. One JSON
// object per line in, one per line out, one request per connection. The
// tabs it opens sit at the end of your row with a flask on them, are never
// selected on your behalf, never enter the session or the history, and go
// when the script says so. `./bench` at the root of the repository speaks
// this protocol from the shell.
//
// Pages a script has opened but you are not looking at live in a window of
// their own, off every screen: WebKit lays out and paints a page only when
// it has a size and a window, and a snapshot of a page that has neither is
// a snapshot of nothing.

@MainActor
final class Bench {
    /// The bookmark button's list held off screen for `dropdown popover`.
    private var dropdownHeld: NSViewController?
    private lazy var dropdownToggle = PassthroughSubject<Bookmark.ID, Never>()
    /// The icons opened over the page held open while the pointer is
    /// elsewhere, for `icons` with "opened": a probe has no pointer on the
    /// column, and the fold would take the titles back in a moment.
    var iconsHeld = false
    private var dropdownMade: (ms: Double, rows: Int) = (0, 0)

    private weak var registry: Browsers?

    private let pageRoom: PageRoom
    let screens = BenchScreens()
    /// One probe follows space names even when the active profile window changes.
    var spaceNames: [String] = []
    private var scrollProbe: ScrollFrames?

    private let approval: any SwitchApproval

    init(windows: Browsers, room: PageRoom, access: BenchAccess) {
        socket = access.socket
        approval = access.approval
        activity = access.activity
        pageRoom = room
        registry = windows
        hoverRows = Hovers(enabled: windows.draws.enabled)
        hoverPills = Hovers(enabled: windows.draws.enabled)
    }

    private let activity: ProcessActivity
    private var awake: ProcessActivity.Lease?

    private weak var browser: Browser?
    private var listener: Int32 = -1
    private var accepting: DispatchSourceRead?
    private var clients: [Int32: (client: BenchClient, watch: AnyCancellable)] = [:]

    /// Where the socket is. Beside the session file, so a test run's bench is
    /// as separate from the real one as everything else it keeps.
    let socket: URL

    /// True while something is listening.
    private(set) var running = false
    private(set) var token: String?

    /// How many covers the last ⌘S laid over what a page had yet to draw
    /// (see Browser.cover).
    var foldCovers = 0
    /// "icloudpair": Sync with iCloud over a stand-in, test runs only.
    private lazy var pairingSuite = "com.officecommun.search.icloudpair." + UUID().uuidString
    private var pair: (sync: ICloudSync, engine: ICloudFolderEngine)?

    /// See the bench's `caret`.
    static func caret(_ editor: NSTextView, in field: NSTextField) -> [String: Any] {
        guard let window = field.window else { return ["error": "no window"] }
        func box(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.maxX, r.maxY].map { Double($0) } }
        func inWindow(_ range: NSRange) -> CGRect {
            window.convertFromScreen(editor.firstRect(forCharacterRange: range, actualRange: nil))
        }
        var seen = field.convert(field.visibleRect, to: nil)
        if let clip = editor.superview as? NSClipView { seen = seen.intersection(clip.convert(clip.bounds, to: nil)) }
        let length = (editor.string as NSString).length
        let selected = editor.selectedRange()
        let caret = inWindow(NSRange(location: selected.upperBound, length: 0))
        let last = length > 0 ? inWindow(NSRange(location: length - 1, length: 1)) : .zero
        return ["text": editor.string, "selected": [selected.location, selected.length],
                "class": String(describing: type(of: field)),
                "seen": box(seen), "caret": box(caret), "last": box(last),
                "field": box(field.convert(field.bounds, to: nil)),
                "clip": (editor.superview as? NSClipView).map { box($0.convert($0.bounds, to: nil)) } ?? [],
                "editor": box(editor.convert(editor.bounds, to: nil)),
                "inset": [Double(editor.textContainerInset.width), Double(editor.textContainer?.lineFragmentPadding ?? 0)]]
    }
    /// Page views the bench keeps hold of after their tab let them go, for
    /// "holdpage" (Tests/closed_process.py).
    private var heldPages: [PageView] = []

    /// A replacement row can appear before the old one disappears (#694).
    /// Route hover to the last visible copy, independent of removal order.
    @MainActor
    final class Hovers {
        private let enabled: Bool
        init(enabled: Bool) { self.enabled = enabled }

        typealias Signal = PassthroughSubject<Bool, Never>
        private var visible: [Tab.ID: [Signal]] = [:]

        subscript(id: Tab.ID) -> Signal? { visible[id]?.last }

        func events(for id: Tab.ID) -> AnyPublisher<Bool, Never>? {
            guard enabled else { return nil }
            let signal = Signal()
            visible[id, default: []].append(signal)
            return signal.handleEvents(receiveCancel: { [weak self, weak signal] in
                self?.visible[id]?.removeAll { $0 === signal }
                if self?.visible[id]?.isEmpty == true { self?.visible[id] = nil }
            }).eraseToAnyPublisher()
        }
    }

    let hoverRows: Hovers
    let hoverPills: Hovers

    /// The key code of a letter on a US keyboard, which is what WebKit reads
    /// alongside the characters; anything else goes as the space bar's.
    static func keyCode(for character: Character) -> UInt16 {
        let codes: [Character: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32,
            "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        ]
        return codes[Character(character.lowercased())] ?? 49
    }

    /// Where the traffic lights are: each one's left edge and its centre's
    /// height from the top, in the window's points.
    static func lights(of window: NSWindow) -> [[Int]] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
            guard let button = window.standardWindowButton(type) else { return nil }
            let frame = button.convert(button.bounds, to: nil)
            return [Int(frame.minX.rounded()), Int((window.frame.height - frame.midY).rounded())]
        }
    }

    /// Search's own window buttons in full screen (FullScreenLights): each
    /// button's left edge and middle from the window's top-left, as `lights`
    /// gives macOS's, and whether it takes a click. None unless Settings asks
    /// for them and the window is in full screen, which a probe tells it with
    /// `ui fullscreen`.
    static func ownLights(of window: NSWindow) -> [[[String: Any]]] {
        func rows(in view: NSView) -> [FullScreenLights.Row] {
            (view as? FullScreenLights.Row).map { [$0] } ?? view.subviews.flatMap(rows(in:))
        }
        guard let content = window.contentView else { return [] }
        return rows(in: content).filter { !$0.isHiddenOrHasHiddenAncestor }.map { row in
            row.buttons.map { button in
                let frame = button.convert(button.bounds, to: nil)
                return ["x": Int(frame.minX.rounded()), "y": Int((window.frame.height - frame.midY).rounded()),
                        "enabled": button.isEnabled]
            }
        }
    }

    func start(for browser: Browser) {
        guard browser.windows === registry, !running else { return }
        let token = Store.testing ? nil : Bench.makeToken()
        guard Store.testing || token != nil else { return }
        self.browser = browser
        let path = socket.path
        try? FileManager.default.createDirectory(
            at: socket.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        unlink(path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        AgentControl.keepQuiet(fd)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let room = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < room else { close(fd); return }
        withUnsafeMutablePointer(to: &address.sun_path) { sun in
            sun.withMemoryRebound(to: CChar.self, capacity: room) { bytes in
                _ = strlcpy(bytes, path, room)
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0,
              LocalSocket.makeNonblocking(fd) else {
            close(fd)
            unlink(path)
            return
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.accept() }
        source.setCancelHandler { close(fd) }
        accepting = source
        listener = fd
        self.token = token
        running = true
        // Only a bound probe can keep Search awake or watch its screens.
        if Store.testing {
            screens.start()
            if !Store.measuring { awake = activity.acquire() }
        }
        source.resume()
    }

    func stop() {
        guard running else { return }
        token = nil
        accepting?.cancel()
        accepting = nil
        listener = -1
        unlink(socket.path)
        clients.values.forEach { $0.client.drop() }
        clients = [:]
        running = false
        awake = nil
        screens.stop()
        scrollProbe?.stop()
        scrollProbe = nil
        heldPages.removeAll()
        lentFrom.removeAll()
        dropdownHeld = nil
        iconsHeld = false
        aiRead = nil
        if let pair {
            pair.sync.turnOff()
            self.pair = nil
            UserDefaults(suiteName: pairingSuite)?.removePersistentDomain(forName: pairingSuite)
        }
        // The tabs a script left open go with it.
        if let browser {
            for tab in browser.tabs where tab.bench && !tab.agent { browser.close(tab) }
        }
    }

    private func accept() {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return }
        // Only this user. The file mode already says so; this says it again,
        // for the day the folder's permissions are not what they were.
        var uid = uid_t(0)
        var gid = gid_t(0)
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
            close(fd)
            return
        }
        guard let client = BenchClient(fd: fd, screens: screens) else { return }
        let watch = client.requests.sink { [weak self] _ in
            self?.clients[fd] = nil
        } receiveValue: { [weak self, weak client] request in
            guard let client else { return }
            self?.handle(request, client.reply)
        }
        clients[fd] = (client, watch)
    }

    // MARK: - the commands

    /// Keep a token only while the bench is open so closing it ends access.
    static func makeToken() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func authorized(_ request: [String: Any], token: String?, testing: Bool) -> Bool {
        if testing { return true }
        guard let token, let given = request["token"] as? String else { return false }
        // Compared in constant time: how long a wrong guess takes says
        // nothing about how much of it was right.
        let expected = Array(token.utf8), offered = Array(given.utf8)
        guard expected.count == offered.count else { return false }
        return timingsafe_bcmp(expected, offered, expected.count) == 0
    }

    private func handle(_ request: [String: Any], _ channel: AutomationReply) {
        let answer = channel.send
        guard Bench.authorized(request, token: token, testing: Store.testing) else {
            answer(["error": "Bench token required or expired — copy it in Settings › About › Developer"])
            return
        }
        // One answer, and always one: a page that never replies to a script
        // would otherwise hold the bench — every later command waits behind it.
        let patience = (request["do"] as? String) == "wait" ? (request["seconds"] as? Double ?? 30) + 5 :
            (request["do"] as? String) == "import-file" ? (request["timeout"] as? Double ?? 120) : 25
        channel.expire(after: patience, with: ["error": "no answer within \(Int(patience)) s"])
        guard let registry else { return answer(["error": "no browser"]) }
        let draws = registry.draws
        // --window N: the Nth window's browser, oldest first; the first
        // window's otherwise.
        let picked = (request["window"] as? Int).flatMap { n in registry.all.indices.contains(n - 1) ? registry.all[n - 1] : nil }
        let live = browser.flatMap { b in registry.all.contains { $0 === b } ? b : nil }
        guard let browser = picked ?? live ?? registry.primary else {
            answer(["error": "no browser"])
            return
        }
        let verb = request["do"] as? String ?? ""

        // With pages shown (`pages on`) the app is no longer hidden: whatever
        // opens or brings back a window would put it on the screen. Refused
        // until `pages off`; listing and closing windows stay.
        if screens.pagesShown {
            let action = request["action"] as? String ?? "list"
            if ["little", "towindow"].contains(verb) || (verb == "windows" && !["list", "close"].contains(action)) {
                answer(["error": "pages are on: run `pages off` before opening or bringing back a window"])
                return
            }
        }

        let call = Invocation(request: request, channel: channel)
        switch verb {
        case "layouts":
            call.readLayouts(in: browser)
        case "pointerlock":
            call.pointerLock(in: browser)
        case "copyaddress":
            call.copyAddress(in: browser)
        case "tabs":
            // A private tab is nobody's business but yours: a test run has none
            // of yours, so there every tab is listed.
            answer(["tabs": browser.tabs.filter { Store.testing || !$0.shy }.map(describe)])

        case "open":
            guard let url = (request["url"] as? String).flatMap(Address.url(from:)) else {
                answer(["error": "open needs a url"])
                return
            }
            // private: a private tab, on a SEARCH_PROBE run only.
            let shy = request["private"] as? Bool == true
            guard !shy || Store.testing else { answer(["error": "open private only works on a --test run"]); return }
            let tab = browser.benchOpen(url, shy: shy)
            // "room": false, left out of every window, as a tab you aren't
            // looking at is: not laid out, and loading in its turn (LoadTurns).
            if request["room"] as? Bool != false { house(tab) }
            answer(describe(tab))

        case "cookies":
            call.cookies(in: browser)
        case "go":
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            guard let url = (request["url"] as? String).flatMap(Address.url(from:)) else {
                answer(["error": "go needs a url"])
                return
            }
            tab.go(to: url)
            answer(describe(tab))

        case "close":
            call.closeTab(in: browser)
        case "wait":
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            let limit = Date().addingTimeInterval(request["seconds"] as? Double ?? 20)
            wait(for: tab, until: limit, channel)

        case "notches":
            call.wheelNotches(in: browser)
        case "pause-capture":
            // A tab's camera or microphone mark pressed, or its menu item
            // chosen (CaptureSign.swift): "device" camera or microphone,
            // "paused" true or false. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "pause-capture only works on a --test run"]); return }
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            let paused = request["paused"] as? Bool ?? true
            switch request["device"] as? String {
            case "camera": tab.pauseCamera(paused)
            case "microphone": tab.pauseMicrophone(paused)
            default: answer(["error": "pause-capture needs a device: camera or microphone"]); return
            }
            answer(["ok": true])

        case "mute":
            call.setMuted(in: browser)
        case "sleep":
            call.sleepTab(in: browser)
        case "reload":
            call.reloadPage(in: browser)
        case "turns":
            call.loadTurns(in: browser)
        case "passes":
            call.loadingPasses(in: browser, using: draws)
        case "tiles":
            // A new tab's site tiles (HomeTiles.swift), through what the
            // tiles themselves call: list, add, edit, move, remove, open,
            // drawn. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "tiles only works on a --test run"]); return }
            let marks = browser.bookmarks
            func list() -> [[String: Any]] {
                marks.tiles.map { ["id": $0.id.uuidString, "name": $0.title, "label": HomeTiles.label($0), "url": $0.url ?? "",
                                   "shown": $0.address.map(TileAddress.shown) ?? "",
                                   "icon": browser.pageServices.display.icons.cached(for: $0.address) != nil] }
            }
            func tile() -> Bookmark? {
                if let at = request["at"] as? Int, marks.tiles.indices.contains(at) { return marks.tiles[at] }
                return (request["id"] as? String).flatMap(UUID.init).flatMap { id in marks.tiles.first { $0.id == id } }
            }
            var said: [String: Any] = [:]
            switch request["action"] as? String ?? "list" {
            case "add":
                if let tab = Bench.find(request, in: browser), request["page"] as? Bool == true {
                    said["problem"] = browser.addTile(from: tab).map { "\($0)" } ?? ""
                } else {
                    said["problem"] = browser.addTile(name: request["name"] as? String ?? "", typed: request["url"] as? String ?? "").map { "\($0)" } ?? ""
                }
            case "edit":
                guard let it = tile() else { answer(["error": "no such tile"]); return }
                said["problem"] = browser.editTile(it.id, name: request["name"] as? String ?? it.title,
                                                   typed: request["url"] as? String ?? it.url ?? "").map { "\($0)" } ?? ""
            case "move":
                guard let it = tile(), let to = request["to"] as? Int else { answer(["error": "move needs a tile and to"]); return }
                if browser.tilesEditable { marks.moveTile(it.id, to: to) } else { said["problem"] = "notEditable" }
            case "remove":
                guard let it = tile() else { answer(["error": "no such tile"]); return }
                if browser.tilesEditable { marks.removeTile(it.id) } else { said["problem"] = "notEditable" }
            case "open":
                guard let it = tile(), let url = it.address else { answer(["error": "no such tile"]); return }
                browser.openBookmark(url)
            case "on", "off":
                browser.prefs.homeTiles = request["action"] as? String == "on"
            case "newtab":
                browser.newTab()
            case "private":
                browser.newShyTab()
            case "list", "drawn":
                break
            default:
                answer(["error": "tiles: list, add, edit, move, remove, open, on, off, newtab, private"]); return
            }
            said["tiles"] = list()
            said["showing"] = HomeTiles.showing(browser)
            said["editable"] = browser.tilesEditable
            said["count"] = HomeTiles.count(browser)
            said["height"] = Double(HomeGrid.height(browser))
            said["fetches"] = browser.pageServices.display.icons.fetchesForTiles
            said["offered"] = browser.active.map(browser.offersTile) ?? false
            said["blank"] = browser.active?.isBlank ?? false
            said["shy"] = browser.active?.shy ?? false
            said["folder"] = marks.homeFolder?.title ?? ""
            answer(said)

        case "openmark":
            // A bookmark opened as the bar opens one. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "openmark only works on a --test run"]); return }
            guard let text = request["url"] as? String, let url = URL(string: text) else { answer(["error": "openmark needs a url"]); return }
            browser.openBookmark(url)
            answer(["active": browser.active?.id.uuidString ?? ""])

        case "pin":
            // Pin a tab, or unpin it with "off". Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "pin only works on a --test run"]); return }
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            // "listed": pinned as a row, or an existing pin made a row
            // (true) or a square (false).
            // "at": let go there, as the column's drag lets go (PinDrop):
            // among the squares (or the rows, with "listed"), or with "off"
            // among the tabs in no group — or into "group".
            var taken: Bool?
            if let at = request["at"] as? Int {
                if request["off"] as? Bool == true {
                    taken = browser.unpinDropped(tab, at: at, group: (request["group"] as? String).flatMap(UUID.init))
                } else {
                    taken = browser.pinDropped(tab, listed: request["listed"] as? Bool ?? false, at: at)
                }
            }
            else if request["off"] as? Bool == true { browser.unpin(tab) }
            else if request["home"] as? Bool == true { browser.goHome(tab) }
            // "icon": a click on a pinned row's icon (PinIconHome), as the
            // icon's own tap does; "took" says whether it was armed.
            else if request["icon"] as? Bool == true { taken = PinIconHome.clicked(tab, in: browser) }
            // "rehome": Replace Pinned Page with Current URL, as the pin's
            // menu does.
            else if request["rehome"] as? Bool == true { browser.rehome(tab) }
            // "everywhere": Keep in Every Space (true) or Only in This Space
            // (false), as the pin's menu does.
            else if let everywhere = request["everywhere"] as? Bool, tab.pin != nil {
                if everywhere { browser.shareEverywhere(tab) } else { browser.keepHere(tab) }
            }
            else if let listed = request["listed"] as? Bool, tab.pin != nil { browser.setListed(tab, listed) }
            else { browser.pin(tab, listed: request["listed"] as? Bool ?? false) }
            answer(["pin": tab.pin ?? "", "listed": tab.listed, "everywhere": tab.everywhere, "pinned": browser.pinnedCount, "home": tab.home?.absoluteString ?? "",
                    "address": tab.address?.absoluteString ?? "", "editingLetter": browser.editingPin == tab.id,
                    "taken": taken.map { $0 as Any } ?? NSNull(),
                    // A pinned row's icon while it takes the pin home
                    // (PinIconHome): its centre, from the window's top left.
                    "icon": browser.columnProbe?.homes.centre(of: tab.id).map { $0 as Any } ?? NSNull()])

        case "dnsfail":
            call.failDNS(in: browser)
        case "select":
            // Picking a tab takes the window over, which the bench never does
            // to someone using it: only on a SEARCH_PROBE run.
            guard Store.testing else {
                answer(["error": "select only works on a --test run — it would take your window over"])
                return
            }
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            browser.select(tab, taking: true)
            answer(describe(tab))

        case "text":
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            house(tab)
            tab.web.evaluateJavaScript("document.body ? document.body.innerText : ''") { value, error in
                if let error { answer(["error": error.localizedDescription]); return }
                var text = (value as? String) ?? ""
                var cut = false
                if text.count > 120_000 { text = String(text.prefix(120_000)); cut = true }
                answer(["text": text, "truncated": cut, "url": tab.address?.absoluteString ?? "", "title": tab.title])
            }

        case "nowplaying":
            call.nowPlaying(in: browser)
        case "imageData":
            call.imageData(in: browser)
        case "page":
            // bench-mcp's page scripts (PageScripts, shared with coding
            // agents), run in Search's own world: read the page or outline
            // it, touch one element of the last read, or check a condition.
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            house(tab)
            func int(_ key: String, _ otherwise: Int) -> Int { (request[key] as? NSNumber)?.intValue ?? otherwise }
            let key = "__benchMCP"
            let script: String
            switch request["script"] as? String {
            case "read":
                script = PageScripts.read(key: key, snap: int("snap", 1), most: int("most", 300),
                                          longest: int("longest", 20000), text: request["text"] as? Bool ?? true)
            case "touch":
                script = PageScripts.touch(key: key, snap: int("snap", 0), index: int("index", -1),
                                           how: request["how"] as? String ?? "", text: request["text"] as? String,
                                           replace: request["replace"] as? Bool ?? true)
            case "check":
                script = PageScripts.check(request["condition"] as? [String: Any] ?? [:])
            case "outline":
                script = PageScripts.outline(key: key, snap: int("snap", 1),
                                             options: request["options"] as? [String: Any] ?? [:])
            default:
                answer(["error": "page needs a script: read, touch, check or outline"])
                return
            }
            tab.web.evaluateJavaScript(script, in: nil, in: Web.world) { result in
                switch result {
                case .success(let value): answer(["value": Bench.plain(value)])
                case .failure(let error): answer(["error": error.localizedDescription])
                }
            }

        case "agents":
            call.agents(in: browser)
        case "agent":
            call.agent(in: browser)
        case "downloads-rows":
            call.downloadRows(in: browser)
        case "devmode":
            call.developerMode(in: browser)
        case "screenshots":
            call.screenshots(in: browser)
        case "pinpreview":
            // A pin's glance (PinPreview.swift) as it stands: why a card
            // would not show now, what it says is waiting, and with "picture"
            // the picture it would show — fetched as the card fetches it,
            // and the pin's sleep after. Test runs only.
            guard Store.testing else { answer(["error": "pinpreview only works on a --test run"]); return }
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            if request["hover"] as? Bool == true { browser.popovers.pinPreview.hover(true, tab: tab, in: browser) }
            var out: [String: Any] = ["refusal": PinPreview.refusal(tab, in: browser) ?? "", "unread": PinPreview.glance(tab) ?? "",
                                      "title": tab.title, "asleep": tab.asleep, "built": tab.built != nil,
                                      "shown": browser.popovers.pinPreview.isShown, "on": browser.prefs.pinPreviews, "last": browser.popovers.pinPreview.last]
            guard request["picture"] as? Bool == true else { answer(out); return }
            channel.keep(tab.preview(width: PinPreviewCard.width).sink { image in
                out["picture"] = image.map { NSStringFromSize($0.size) } ?? ""
                out["asleepAfter"] = tab.asleep
                out["builtAfter"] = tab.built != nil
                answer(out)
            })

        case "kept":
            call.keptFiles(in: browser)
        case "player":
            call.player(in: browser)
        case "eval":
            // "little": true, in the newest small window's page.
            guard let tab = Bench.page(request, in: browser) else { answer(Bench.missing(request)); return }
            guard let js = request["js"] as? String else { answer(["error": "eval needs js"]); return }
            house(tab)
            // Search's own world is where its page scripts live (see Web.world).
            if request["world"] as? String == "search" {
                tab.web.evaluateJavaScript(js, in: nil, in: Web.world) { result in
                    switch result {
                    case .success(let value): answer(["value": Bench.plain(value)])
                    case .failure(let error): answer(["error": error.localizedDescription])
                    }
                }
                return
            }
            tab.web.evaluateJavaScript(js) { value, error in
                if let error { answer(["error": error.localizedDescription]); return }
                answer(["value": Bench.plain(value)])
            }

        case "tap":
            // A real click on an element, delivered to the view as mouse
            // events — trusted, as a hand's is — where `click` only runs
            // element.click() in the page, which a password manager, for one,
            // is right to ignore. `text=Sign in` picks a button or link by its
            // words. "little": true, in the newest small window's page. Only
            // on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "tap only works on a --test run — it would click in your page"]); return }
            guard let tab = Bench.page(request, in: browser), let selector = request["selector"] as? String else { answer(Bench.missing(request)); return }
            house(tab)
            let view = tab.web
            view.evaluateJavaScript(Bench.locate(selector)) { value, error in
                guard let point = value as? [Double], point.count == 2, view.window != nil else {
                    answer(["error": error?.localizedDescription ?? "nothing matches \(selector)"])
                    return
                }
                // Held while clicking: "shift", "cmd", "opt".
                var held: NSEvent.ModifierFlags = []
                for name in request["mods"] as? [String] ?? [] {
                    if name == "shift" { held.insert(.shift) }
                    if name == "cmd" { held.insert(.command) }
                    if name == "opt" { held.insert(.option) }
                }
                // "button": "middle" clicks with the middle button.
                let middle = request["button"] as? String == "middle"
                PageHands.click(view, at: point, held: held, middle: middle)
                answer(["ok": true, "at": point.map { Int($0) }])
            }

        case "click", "type", "submit":
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            guard let selector = request["selector"] as? String else {
                answer(["error": "\(verb) needs a selector"])
                return
            }
            house(tab)
            let text = request["text"] as? String ?? ""
            tab.web.evaluateJavaScript(Bench.act(verb, selector: selector, text: text)) { value, error in
                if let error { answer(["error": error.localizedDescription]); return }
                let said = (value as? String) ?? "?"
                answer(said == "ok" ? ["ok": true] : ["error": said])
            }

        case "towindow":
            // A tab to another window, as its menu's Move to Window does: to
            // the Nth, or a new one. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "towindow only works on a --test run"]); return }
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            if let at = request["at"] as? [Double], at.count == 2 {
                // Let go at a point of the screen, as a drag out of the row.
                let taken = browser.dragOut(tab, at: NSPoint(x: at[0], y: at[1]))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { answer(["taken": taken, "windows": registry.all.count]) }
                return
            }
            let n = request["to"] as? Int
            let target = n.flatMap { registry.all.indices.contains($0 - 1) ? registry.all[$0 - 1] : nil }
            if n != nil, target == nil { answer(["error": "no window \(n ?? 0)"]); return }
            browser.moveToWindow(tab, target)
            answer(["windows": registry.all.count])

        case "iphoneask":
            call.phonePrompt(in: browser)
        case "news":
            call.news(in: browser)
        case "quit":
            call.quit()
        case "alive":
            call.alive(in: browser, windows: registry)
        case "holdpage":
            // Holds a tab's page view, as a call still waiting on the page
            // does, so a test can close or sleep the tab and see whether the
            // page and its process go anyway (#1806). "release": true lets
            // go of every one held. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "holdpage only works on a --test run"]); return }
            if request["release"] as? Bool == true {
                self.heldPages = []
                answer(["held": 0])
                return
            }
            if request["id"] != nil {
                guard let tab = Bench.find(request, in: browser), let web = tab.built else { answer(["error": "no page to hold"]); return }
                self.heldPages.append(web)
            }
            answer(["held": self.heldPages.count, "closed": self.heldPages.map { Web.closed($0) }])

        case "windows":
            call.windows(in: browser, windows: registry)
        case "middle":
            // The middle button pressed and let go at X Y of a tab's page (its
            // own points from the top left), handed to its view as AppKit
            // would: the page sees trusted mousedown, mouseup and auxclick.
            // Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "middle only works on a --test run"]); return }
            guard let tab = Bench.find(request, in: browser), let x = request["x"] as? Double, let y = request["y"] as? Double
            else { answer(Bench.missing(request)); return }
            house(tab)
            let web = tab.web
            let before = browser.tabs.count
            let inView = NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y)
            let point = web.convert(inView, to: nil)
            for type in [NSEvent.EventType.otherMouseDown, .otherMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: web.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .otherMouseDown ? 1 : 0
                ) else { continue }
                // A made event is button 0; the middle is 2, set on its CG form.
                guard let cg = event.cgEvent else { continue }
                cg.setIntegerValueField(.mouseEventButtonNumber, value: 2)
                let middle = NSEvent(cgEvent: cg) ?? event
                if type == .otherMouseDown { web.otherMouseDown(with: middle) } else { web.otherMouseUp(with: middle) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                answer(["tabsBefore": before, "tabsAfter": browser.tabs.count])
            }

        case "columnmenu":
            call.columnMenu(in: browser)
        case "picturemenu":
            // The right-click menu over a picture, as PageView makes it from
            // WebKit's (PictureMenu.shape), from a menu of WebKit's that is
            // only described — "items": its items' identifiers, in order —
            // never shown. "src": the picture's address, "keep": an
            // extension's right-click items are about. The titles it ends
            // with, and whether it became this app's. Test runs only.
            guard Store.testing else { answer(["error": "picturemenu only works on a --test run"]); return }
            guard let tab = Bench.page(request, in: browser), let ids = request["items"] as? [String] else { answer(Bench.missing(request)); return }
            house(tab)
            let menu = NSMenu()
            for id in ids {
                let item = NSMenuItem(title: id.replacingOccurrences(of: "WKMenuItemIdentifier", with: ""), action: nil, keyEquivalent: "")
                item.identifier = NSUserInterfaceItemIdentifier(id)
                menu.addItem(item)
            }
            let url = (request["src"] as? String).flatMap(URL.init(string:))
            let web = tab.web
            let replaced = PictureMenu.shape(menu, picture: url, keep: request["keep"] as? Bool == true,
                                             board: tab.services.clipboard.board, items: { web.surfaceOwner?.pagePictureItems(for: $0) ?? [] }, retarget: { $0.representedObject = url })
            answer(["replaced": replaced, "titles": menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                    "retargeted": menu.items.filter { $0.representedObject != nil }.map(\.title)])

        case "linkmenu":
            // A right-click at X Y of a tab's page (its own points from the
            // top left), and the item named "pick" chosen from the menu that
            // comes up; "little": true, in the newest small window's page.
            // Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "linkmenu only works on a --test run"]); return }
            guard let tab = Bench.page(request, in: browser), let x = request["x"] as? Double, let y = request["y"] as? Double,
                  let pick = request["pick"] as? String
            else { answer(Bench.missing(request)); return }
            house(tab)
            let web = tab.web
            let inView = NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y)
            let point = web.convert(inView, to: nil)
            let probe = PageMenuProbe(choice: pick)
            web.menuState.probe = probe
            for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: web.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .rightMouseDown ? 1 : 0
                ) else { continue }
                if type == .rightMouseDown { web.rightMouseDown(with: event) } else { web.rightMouseUp(with: event) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                answer([
                    "tabs": browser.tabs.map { Bench.short($0) },
                    "urls": browser.tabs.map { $0.address?.absoluteString ?? "" },
                    "active": browser.activeID.flatMap { id in browser.tabs.first { $0.id == id } }.map { Bench.short($0) } ?? "",
                    "menu": probe.titles,
                ])
            }

        case "shot":
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            house(tab)
            let path = (request["path"] as? String)
                ?? NSTemporaryDirectory() + "search-bench-\(Bench.short(tab)).png"
            let width = request["width"] as? Double
            shoot(tab, to: URL(fileURLWithPath: path), width: width, channel)

        case "snap":
            // Capture… (Snap.swift). start, stop and state work the layer as
            // the menu does; area X Y W H, element X Y and page choose as a
            // drag, a click or Whole Page would, the picture going to `path`
            // and to a pasteboard of the bench's own, never the Mac's.
            guard Store.testing, let probe = browser.capture.probe else {
                answer(["error": "snap only works on a --test run"])
                return
            }
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            let mode = request["mode"] as? String ?? "state"
            func number(_ key: String) -> Double { (request[key] as? NSNumber)?.doubleValue ?? 0 }
            switch mode {
            case "start", "stop", "state":
                if mode == "start" {
                    probe.last = nil
                    probe.board.clearContents()
                }
                if mode == "start", !browser.snapping { browser.toggleSnap() }
                if mode == "stop" { browser.stopSnapping() }
                // "taken": what the layer itself last took, from a press
                // handed to the page (split mouse … to view), and the PNG
                // on the bench's own pasteboard, never the Mac's.
                var taken = probe.last?.outcome.report ?? [:]
                taken["kind"] = probe.last?.kind.rawValue
                let copied = probe.board.data(forType: .png).flatMap(NSBitmapImageRep.init(data:))
                let reading = tab.web.evaluation("!!(window.__officeCapture && window.__officeCapture.live())")
                channel.keep(reading.sink { live in
                    answer(["snapping": browser.snapping, "live": (live as? Bool) ?? false,
                            "on": browser.prefs.capturesPages, "taken": taken,
                            "copied": copied.map { [$0.pixelsWide, $0.pixelsHigh] } ?? []])
                })
            case "area", "element", "page":
                house(tab)
                let path = (request["path"] as? String)
                    ?? NSTemporaryDirectory() + "search-bench-snap-\(Bench.short(tab)).png"
                let choose = mode == "area" ? "window.__officeCapture.area(x, y, w, h);"
                    : mode == "element" ? "window.__officeCapture.element(x, y);" : "window.__officeCapture.page();"
                let request = tab.web.callResult(SnapGeometry.script + "\nreturn await new Promise(function (answer) { window.__officeCapture.on(answer); \(choose) });",
                                                 arguments: ["x": number("x"), "y": number("y"), "w": number("w"), "h": number("h")])
                channel.keep(request.sink { value in
                    guard let choice = SnapGeometry.Choice(value) else { answer(["error": "nothing chosen"]); return }
                    let task = Task {
                        let outcome = await browser.snap(choice, in: tab, to: URL(fileURLWithPath: path))
                        answer(outcome.report)
                    }
                    channel.keep(AnyCancellable { task.cancel() })
                })
            default:
                answer(["error": "snap start|stop|state|area|element|page"])
            }

        case "probe":
            call.probe(in: browser)
        case "press":
            call.press(in: browser, windows: registry)
        case "key":
            // Keys pressed on a tab, as real key events handed to its view —
            // for what the page does with them, and what comes back unused.
            // Only on a SEARCH_PROBE run: it types into a page.
            guard Store.testing else { answer(["error": "key only works on a --test run — it would type into your page"]); return }
            guard let tab = Bench.find(request, in: browser), let text = request["text"] as? String else { answer(Bench.missing(request)); return }
            house(tab)
            let view = tab.web
            // As a click on the page leaves them (PageView.takeFocusAsIfClicked).
            view.takeFocusAsIfClicked()
            let before = browser.pageServices.input.quieted
            // What WebKit sends back through the app because the page didn't
            // use it: a key press seen here again after it was handed over.
            var pressed: [NSEvent] = []
            var resent = 0
            let watch = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if pressed.contains(where: { PageView.same($0, event) }) { resent += 1 }
                return event
            }
            // "code": one key by its code (51 is ⌫), with "mods" held:
            // shift, option, command, control.
            if let code = request["code"] as? Int {
                var flags: NSEvent.ModifierFlags = []
                for name in request["mods"] as? [String] ?? [] {
                    switch name {
                    case "shift": flags.insert(.shift)
                    case "option": flags.insert(.option)
                    case "command": flags.insert(.command)
                    case "control": flags.insert(.control)
                    default: break
                    }
                }
                _ = PageHands.key(view, code: UInt16(code), characters: text, flags: flags) { pressed.append($0) }
            } else {
                PageHands.type(text, into: view) { pressed.append($0) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if let watch { NSEvent.removeMonitor(watch) }
                answer(["typed": text, "sentBackUnused": resent, "quieted": browser.pageServices.input.quieted - before])
            }

        case "resize":
            call.resize(in: browser)
        case "hoversweep":
            // The pointer taken down the column's rows and back, one row a
            // frame, for what each crossing costs: how many rows were built
            // again, and how long each pass of the main run loop took
            // meanwhile, from waking to going back to sleep (the event,
            // SwiftUI's update, layout, Core Animation's commit). A hidden
            // probe's window gets no pointer, so each step calls the rows'
            // own hover answers, the one left and then the one entered, as
            // AppKit hands them over in one pass. Test runs only.
            guard Store.testing else { answer(["error": "hoversweep is for test runs"]); return }
            guard let window = browser.window ?? browser.windows.frontWindow, browser.prefs.sidebar else {
                answer(["error": "hoversweep needs the tabs down the side"])
                return
            }
            let prefs = browser.prefs
            // The rows on screen, top to bottom.
            let fit = Int((Double(window.frame.height) - Double(browser.prefs.stripHeight) - 60) / (Double(prefs.sideRow) + 2))
            let order = browser.displayedTabs.map(\.id).filter { self.hoverRows[$0] != nil }
            let rows = max(1, min(request["rows"] as? Int ?? fit, fit, order.count))
            let interval = request["interval"] as? Double ?? 1.0 / 60
            let ids = Array(order.prefix(rows))
            let path = ids + ids.reversed().dropFirst()
            var under: Tab.ID?
            func send(_ id: Tab.ID?) {
                if let under, under != id { self.hoverRows[under]?.send(false) }
                if let id, id != under { self.hoverRows[id]?.send(true) }
                under = id
            }
            let clock = LoopClock()
            draws.bodies = [:]
            clock.start()
            func walk(_ n: Int) {
                guard n < path.count else {
                    send(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        clock.stop()
                        let crossings = path.count
                        answer([
                            "rows": rows, "crossings": crossings, "tabs": browser.tabs.count,
                            "bodies": draws.bodies,
                            "crossingMs": LoopClock.summary(clock.marked),
                            "otherMs": LoopClock.summary(clock.unmarked),
                        ])
                    }
                    return
                }
                clock.mark()
                send(path[n])
                DispatchQueue.main.asyncAfter(deadline: .now() + interval) { walk(n + 1) }
            }
            walk(0)

        case "paceframes":
            call.paceFrames(in: browser)
        case "foldframes":
            call.foldFrames(in: browser)
        case "scrollframes":
            // A page flung up and down, frame by frame, in the staged window
            // or a bare WKWebView beside it (ScrollFrames.swift).
            guard Store.testing else { answer(["error": "scrollframes is for test runs"]); return }
            let scroll = scrollProbe ?? ScrollFrames()
            scrollProbe = scroll
            scroll.run(browser, request, channel)

        case "foldtime":
            // ⌘S, timed: each pass of the main run loop for the next 0.7 s,
            // from waking to going back to sleep, with when it started after
            // the press, the page's width at its end, and the rows built in
            // it. The first pass is the press itself, whatever it costs
            // before the slide can start. Test runs only.
            guard Store.testing else { answer(["error": "foldtime is for test runs"]); return }
            guard let web = browser.active?.built else { answer(["error": "foldtime needs a page on screen"]); return }
            var passes: [[String: Any]] = []
            var woke: CFAbsoluteTime = 0
            var rows = 0
            // The window's buttons' slide, as Core Animation was given it:
            // the column's own motion in its terms (see Fold.slide).
            var lights: [String: Any]?
            // Where the column's rows are, across the window, as it slides:
            // the left edge of the views catching a middle click on each
            // row (MiddleClick), the column's only AppKit views.
            func columnX() -> Any { FoldFrames.columnX(browser) as Any? ?? NSNull() }
            func buttonOffset() -> Any {
                guard let bar = Fold.titlebar(in: browser.window), let layer = bar.layer else { return NSNull() }
                return layer.value(forKeyPath: "transform.translation.x") as? Double ?? 0
            }
            let pressed = CFAbsoluteTimeGetCurrent()
            let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { _, _ in
                woke = CFAbsoluteTimeGetCurrent()
            }
            let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
                let now = CFAbsoluteTimeGetCurrent()
                let start = woke > 0 ? woke : pressed
                let built = draws.bodies["row", default: 0]
                passes.append(["at": ((start - pressed) * 1000).rounded(), "ms": ((now - start) * 10000).rounded() / 10,
                               "page": Double(web.frame.width), "rows": built - rows, "folded": browser.folded,
                               "away": browser.foldingAway, "peeking": browser.peeking, "column": columnX(), "buttonOffset": buttonOffset(), "held": browser.fadeHeld,
                               // Covers over what the page has yet to draw (Browser.cover).
                               "covered": web.subviews.filter { $0 is FoldCover }.count])
                rows = built
                woke = 0
                if lights == nil, let slide = Fold.titlebar(in: browser.windows.frontWindow)?.layer?.animation(forKey: "fold") {
                    lights = ["kind": slide is CASpringAnimation ? "spring" : "eased", "duration": slide.duration,
                              "path": (slide as? CABasicAnimation)?.keyPath ?? "",
                              "timing": slide.timingFunction.map { "\($0)" } ?? ""]
                }
            }
            for observer in [wake, sleep].compactMap({ $0 }) { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
            draws.bodies = [:]
            self.foldCovers = 0
            // "reduceMotion": the Mac's Reduce Motion as this run should see
            // it (true, false, or null for the Mac's own), kept afterwards.
            if request.keys.contains("reduceMotion") { browser.prefs.motion.testReduceMotion = request["reduceMotion"] as? Bool }
            let before = Double(web.frame.width)
            browser.toggleFold()
            // "twice": ⌘S again at once, while the page takes its room.
            if request["twice"] as? Bool == true { browser.toggleFold() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                for observer in [wake, sleep].compactMap({ $0 }) { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
                answer(["folded": browser.folded, "pageBefore": before, "passes": passes, "lights": lights ?? NSNull(),
                        "slides": browser.prefs.slidesColumn, "covers": self.foldCovers,
                        "coveredAfter": web.subviews.filter { $0 is FoldCover }.count])
            }

        case "selecttold":
            call.selectTold(in: browser)
        case "selecttime":
            call.selectTime(in: browser, using: draws)
        case "movetime":
            call.moveTime(in: browser, using: draws)
        case "bodies":
            call.bodies(using: draws)
        case "perfwatch":
            call.observePerformance(in: browser, windows: registry, using: draws)
        case "perftimed":
            // Another bench command ("inner"), with the main run loop's
            // passes from just before it for `seconds`: how long the call
            // held the main thread, and what it set off after. Test runs only.
            guard Store.testing else { answer(["error": "perftimed is for test runs"]); return }
            guard let inner = request["inner"] as? [String: Any] else { answer(["error": "perftimed needs inner"]); return }
            let seconds = min(10, request["seconds"] as? Double ?? 0.8)
            let cpu0 = PerfLog.cpuMs()
            let start = CFAbsoluteTimeGetCurrent()
            let samples = Bench.timePasses(draws: draws, for: seconds, from: start)
            var reply: [String: Any] = [:]
            var call = 0.0
            let nested = AutomationReply()
            channel.keep(nested.messages.sink { r in
                reply = r
                call = ((CFAbsoluteTimeGetCurrent() - start) * 10000).rounded() / 10
            })
            channel.keep(AnyCancellable { nested.cancel() })
            handle(inner, nested)
            channel.keep(samples.sink { passes in
                var out = PerfLog.summary(passes)
                out["callMs"] = call
                out["cpuMs"] = ((PerfLog.cpuMs() - cpu0) * 10).rounded() / 10
                out["reply"] = reply
                answer(out)
            })

        case "perfkeyspace":
            call.timeSpaceKey(in: browser)
        case "perfselect":
            call.timeSelection(in: browser, using: draws)
        case "spacetime":
            call.timeSpace(in: browser, using: draws)
        case "swipetime":
            call.timeSwipe(in: browser, using: draws)
        case "spacenotch":
            call.spaceNotch(in: browser)
        case "spacestroke":
            call.spaceStroke(in: browser, windows: registry)
        case "edgetime":
            call.edgeTime(in: browser, using: draws)
        case "bookmarksweep":
            call.bookmarkSweep(in: browser, using: draws)
        case "mail":
            call.mail(in: browser)
        case "keeppage":
            call.keepPage(in: browser, using: draws)
        case "pointer":
            call.pointer(in: browser)
        case "edgeask":
            call.edgeRequest(in: browser)
        case "loadingline":
            call.loadingLine(in: browser)
        case "hit":
            call.hitTest(in: browser)
        case "field":
            call.addressField(in: browser)
        case "switcher":
            call.tabSwitcher(in: browser, windows: registry)
        case "recording":
            // The recording pill (RecordingIndicator.swift): lines put up as
            // ExtensionCapture would, a page lent to it, what it shows, and a
            // picture of it drawn off every screen. A test run never puts
            // the pill itself on a screen. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "recording only works on a --test run"]); return }
            let pill = browser.pageServices.extensions.indicator
            func state(_ extra: [String: Any] = [:]) -> [String: Any] {
                var out: [String: Any] = [
                    "lines": pill.lines.map { [$0.id, $0.name, $0.what] },
                    "shown": pill.shown.map(\.id),
                    "recordingTabs": browser.tabs.filter(\.recording).map { Bench.short($0) },
                    "onScreen": NSApp.windows.contains { $0 is NSPanel && $0.isVisible && $0.contentView?.subviews.contains { $0 is NSHostingView<PillView> } == true },
                ]
                out.merge(extra) { _, new in new }
                return out
            }
            switch request["action"] as? String ?? "state" {
            case "show":
                let names = request["names"] as? [String] ?? ["Loom"]
                let what = request["what"] as? String ?? "is recording your screen"
                let page = Bench.find(request, in: browser)?.built
                let site = request["site"] as? Bool ?? false
                pill.update(names.map { RecordingLine(id: $0.lowercased(), name: $0, what: what, dismissible: site) }, pages: page.map { [$0] } ?? [])
                answer(state())
            case "stop":
                var stopped = ""
                let observation = pill.stopRequests.sink { stopped = $0 }
                defer { observation.cancel() }
                pill.stop(request["name"] as? String ?? "")
                answer(state(["stopped": stopped]))
            case "dismiss":
                pill.dismiss(request["name"] as? String ?? "")
                answer(state())
            case "clear": pill.update([]); answer(state())
            case "host", "release":
                guard let tab = Bench.find(request, in: browser), let web = tab.built else { answer(Bench.missing(request)); return }
                // Where the page was before it was lent, to check it comes back there.
                if request["action"] as? String == "host" {
                    self.lentFrom[ObjectIdentifier(web)] = web.superview.map { WeakView($0) } ?? WeakView(nil)
                    pill.host(web)
                } else {
                    pill.release(web)
                }
                let home = self.lentFrom[ObjectIdentifier(web)]?.view
                answer(state(["hosted": pill.hosts(web), "backHome": web.superview === home]))
            case "picture":
                guard let path = request["path"] as? String, let rep = pill.picture(dark: request["dark"] as? Bool == true),
                      let data = rep.representation(using: .png, properties: [:]) else { answer(["error": "no picture"]); return }
                try? data.write(to: URL(fileURLWithPath: path))
                answer(state(["saved": path]))
            default: answer(state())
            }

        case "suggest":
            call.suggest(in: browser)
        case "sitesearch":
            call.siteSearch(in: browser)
        case "bookmark":
            call.bookmark(in: browser)
        case "dropdown":
            // The bookmark button's list, laid out off every screen, never in
            // a popover: its height as it opens, the list's part of it, and
            // how tall the tree is with every folder open.
            // "popover": the list in the controller a popover is given, off
            // every screen, and the size it asks its popover for (a SwiftUI
            // popover follows its controller's preferred size); with a
            // folder's name, that folder opened or closed in it first, as a
            // click on its row does; "close" lets it go. A hidden probe's
            // window never puts a real popover up. Only on a SEARCH_PROBE run.
            if let what = request["popover"] as? String {
                guard Store.testing else { answer(["error": "dropdown popover only works on a --test run"]); return }
                switch what {
                case "open":
                    // How long the list took to be made and laid out, and how
                    // many of its rows were built for it (idea 879).
                    draws.bodies["bookmarkRow"] = 0
                    let start = CACurrentMediaTime()
                    let list = BookmarksDropdown(browser: browser, bookmarks: browser.bookmarks,
                                                 toggles: dropdownToggle.eraseToAnyPublisher())
                    let held = NSHostingController(rootView: list)
                    held.sizingOptions = [.preferredContentSize]
                    _ = held.view
                    held.view.layoutSubtreeIfNeeded()
                    held.view.frame.size = held.preferredContentSize
                    held.view.layoutSubtreeIfNeeded()
                    held.view.displayIfNeeded()
                    self.dropdownMade = ((CACurrentMediaTime() - start) * 1000, draws.bodies["bookmarkRow"] ?? 0)
                    self.dropdownHeld = held
                case "close": self.dropdownHeld = nil
                default:
                    if let folder = Bookmarks.folders(browser.bookmarks.roots).first(where: { $0.node.title == what }) {
                        dropdownToggle.send(folder.node.id)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    self.dropdownHeld?.view.layoutSubtreeIfNeeded()
                    answer(["popover": Double(self.dropdownHeld?.preferredContentSize.height ?? 0),
                            "madeMs": self.dropdownMade.ms, "rowsBuilt": self.dropdownMade.rows])
                }
                return
            }
            let dropdown = BookmarksDropdown(browser: browser, bookmarks: browser.bookmarks)
            let whole = NSHostingView(rootView: dropdown).fittingSize
            let all = Set(Bookmarks.folders(browser.bookmarks.roots).map(\.node.id))
            let outline = BookmarkOutline(bookmarks: browser.bookmarks, expanded: .constant(all), open: { _ in }, openInNewTab: { _ in })
                .padding(6)
                .frame(width: 280)
            // As it opens, folders closed: what the list was once sized by.
            let closed = BookmarkOutline(bookmarks: browser.bookmarks, expanded: .constant([]), open: { _ in }, openInNewTab: { _ in })
                .padding(6)
                .frame(width: 280)
            // And as it opens now, with what opens with it.
            let opening = BookmarksDropdown.opening(browser.bookmarks.roots)
            let shown = BookmarkOutline(bookmarks: browser.bookmarks, expanded: .constant(opening), open: { _ in }, openInNewTab: { _ in })
                .padding(6)
                .frame(width: 280)
            answer(["height": Double(whole.height), "width": Double(whole.width), "list": Double(dropdown.listHeight),
                    "listAllOpen": Double(BookmarksDropdown.listHeight(browser.bookmarks.roots, open: nil)),
                    "allOpen": Double(NSHostingView(rootView: outline).fittingSize.height),
                    "closed": Double(NSHostingView(rootView: closed).fittingSize.height),
                    "shown": Double(NSHostingView(rootView: shown).fittingSize.height),
                    "opening": opening.count])

        case "bar":
            call.addressBar(in: browser)
        case "marks":
            call.marks(in: browser)
        case "import":
            call.importData(in: browser)
        case "import-preview":
            call.previewImport(in: browser)
        case "import-file":
            call.importFile(in: browser)
        case "export-spaces":
            call.exportSpaces(in: browser)
        case "import-spaces-file":
            call.importSpaces(in: browser)
        case "remove-folder":
            call.removeFolder(in: browser)
        case "passwords":
            call.passwords(in: browser)
        case "history":
            call.history(in: browser)
        case "import-file-start":
            call.startImport(in: browser)
        case "import-file-status":
            call.importStatus(in: browser)
        case "import-file-cancel":
            call.cancelImport(in: browser)
        case "caret":
            call.caret(in: browser)
        case "fieldscroll":
            call.fieldScroll(in: browser)
        case "tab-type":
            call.typeInTab(in: browser)
        case "settings":
            call.settings(in: browser)
        case "icloud":
            call.cloud(in: browser)
        case "icloudpair":
            // Sync with iCloud between two hidden probes (Tests/icloud_two_macs.py),
            // over a shared folder rather than CloudKit (ICloudStandIn.swift):
            // this Mac's real pins, folders and rows, a stand-in iCloud.
            // "start" FOLDER joins, "sync" puts up what changed here, "fetch"
            // takes what the other wrote (ONLY: records whose names start
            // so), "stop". Test runs only.
            guard Store.testing else { answer(["error": "icloudpair only works on a --test run"]); return }
            let suite = pairingSuite
            func state(_ extra: [String: Any] = [:]) -> [String: Any] {
                var out: [String: Any] = ["joined": self.pair?.sync.joined ?? false,
                                          "records": (self.pair?.sync.ledger.values.keys.sorted() ?? [])]
                // The open tabs as History › Tabs on Your Other Devices lists
                // them (idea 1112): this Mac's record as it stands in the
                // ledger, and each other device's, by section: its group's
                // name (null: in none) and its pages' addresses.
                func sections(_ tabs: DeviceTabs) -> [[String: Any]] {
                    tabs.sections.map { ["group": $0.group?.name ?? NSNull(), "colour": $0.group?.colour ?? NSNull(),
                                         "pages": $0.pages.map(\.url)] }
                }
                if let sync = self.pair?.sync {
                    out["mine"] = sync.ledger.values[sync.ledger.deviceKey]
                        .flatMap { SyncRecord.decode(DeviceTabs.self, $0) }.map(sections) ?? []
                    out["others"] = sync.devices.map { ["name": ICloudSync.title($0.tabs), "sections": sections($0.tabs)] }
                }
                for (key, value) in extra { out[key] = value }
                return out
            }
            switch request["action"] as? String ?? "state" {
            case "start":
                guard self.pair == nil, let path = request["folder"] as? String, !path.isEmpty else { answer(["error": "start needs FOLDER, once"]); return }
                guard let defaults = UserDefaults(suiteName: suite) else { answer(["error": "no defaults"]); return }
                defaults.removePersistentDomain(forName: suite)
                let engine = ICloudFolderEngine(folder: URL(fileURLWithPath: path, isDirectory: true))
                let sync = ICloudSync(local: browser.windows.synchronization.mac, defaults: defaults, file: nil,
                                  available: true, mac: ThisMac.fingerprint,
                                  activity: browser.windows.synchronization.activity, engines: engine)
            self.pair = (sync, engine)
                sync.turnOn()
                Task { @MainActor in
                    await sync.join()
                    answer(state(["sent": engine.flush()]))
                }
            case "sync":
                guard let pair = self.pair else { answer(["error": "not started"]); return }
                pair.sync.publish()
                answer(state(["sent": pair.engine.flush()]))
            case "fetch":
                guard let pair = self.pair else { answer(["error": "not started"]); return }
                pair.engine.only = request["only"] as? String
                Task { @MainActor in
                    try? await pair.engine.fetch()
                    answer(state())
                }
            case "stop":
                self.pair?.sync.turnOff()
                self.pair = nil
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
                answer(state())
            default:
                answer(state())
            }

        case "menus":
            call.menus(in: browser)
        case "textcheck":
            call.checkText(in: browser)
        case "menu":
            call.menu(in: browser)
        case "keyeq":
            call.keyEquivalent(in: browser)
        case "image-data":
            // What Copy Image would put on the pasteboard, without putting it
            // there: the picture at an address, read as the menu reads it.
            guard Store.testing else { answer(["error": "image-data only works on a --test run"]); return }
            guard let tab = (request["id"] as? String).flatMap({ id in browser.tabs.first { $0.id.uuidString.lowercased().hasPrefix(id) } }) ?? browser.active,
                  let text = request["url"] as? String, let url = URL(string: text)
            else { answer(["error": "image-data needs a url"]); return }
            Task {
                let data = await browser.imageData(at: url, in: tab)
                let image = data.flatMap { NSImage(data: $0) }
                answer(["bytes": data?.count ?? 0, "image": image.map { [Int($0.size.width), Int($0.size.height)] } ?? []])
            }

        case "find":
            call.findText(in: browser)
        case "translate":
            call.translate(in: browser)
        case "visible":
            call.visible(verb)
        case "ai":
            // The AI add-on's requests against a stand-in on this Mac: "mock"
            // points every provider at it, "key" keeps a made-up key for the
            // run (in memory), "ask" sends one question and gives back the
            // whole answer or the error. Only on a SEARCH_PROBE run, and only
            // ever to the loopback address.
            guard Store.testing else { answer(["error": "ai only works on a --test run"]); return }
            let assistance = browser.windows.assistance
            switch request["action"] as? String {
            case "mock":
                guard let url = (request["url"] as? String).flatMap(URL.init(string:)),
                      assistance.useTestServer(url)
                else { answer(["error": "ai mock needs an address on this Mac"]); return }
                answer(["mock": url.absoluteString])
            case "key":
                guard let provider = (request["provider"] as? String).flatMap(AIProvider.init(rawValue:)),
                      let key = request["key"] as? String
                else { answer(["error": "ai key PROVIDER KEY"]); return }
                let saved = assistance.account.keys.save(key, for: provider)
                answer(["saved": "\(saved)", "hint": assistance.account.keys.hint(for: provider) ?? ""])
            case "ask":
                guard let provider = (request["provider"] as? String).flatMap(AIProvider.init(rawValue:)) else {
                    answer(["error": "ai ask PROVIDER MODEL TEXT"]); return
                }
                let model = request["model"] as? String ?? provider.defaultModel
                let stream = assistance.account.client.stream(provider, model: model, system: "You are a test.",
                                                    messages: [AIMessage(role: .user, text: request["text"] as? String ?? "")],
                                                    key: assistance.account.keys.key(for: provider))
                Task { @MainActor in
                    var text = "", pieces = 0
                    do {
                        for try await piece in stream { text += piece; pieces += 1 }
                        answer(["text": text, "pieces": pieces])
                    } catch {
                        answer(["error": error.localizedDescription, "text": text])
                    }
                }
            case "signin":
                // OpenRouter's sign-in, against the stand-in: the tab it opens,
                // and a moment later whether a key is kept.
                assistance.account.signIn.start(in: browser)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    answer(["kept": assistance.account.keys.hint(for: .openRouter) ?? "", "waiting": assistance.account.signIn.waiting, "tabs": browser.tabs.count])
                }
            case "engine":
                let engine = assistance.engine
                // A test run's engine (engine.sh, signed ad-hoc) and a folder
                // of models shared between test worlds; then the state.
                if let path = request["path"] as? String {
                    engine.stop()
                    engine.testEngine = URL(fileURLWithPath: path)
                }
                if let models = request["models"] as? String { engine.testModels = URL(fileURLWithPath: models, isDirectory: true) }
                engine.refreshState()
                let running = engine.running
                answer(["state": "\(engine.state)", "available": engine.available,
                        "trusted": engine.testEngine.map { AIEngine.trusted($0) } ?? false,
                        "pid": Int(running.pid), "ready": running.ready])
            case "use":
                // The add-on on, answered by this provider (and model).
                guard let provider = (request["provider"] as? String).flatMap(AIProvider.init(rawValue:)) else {
                    answer(["error": "ai use PROVIDER [MODEL]"]); return
                }
                browser.prefs.ai = true
                browser.prefs.aiProvider = provider
                if let model = request["model"] as? String { browser.prefs.setAIModel(model, for: provider) }
                answer(["provider": provider.rawValue, "model": browser.prefs.aiModel(for: provider)])
            case "summarize", "question":
                // The menu's Summarize Page or Ask About This Page… on a tab,
                // then — for a question — the question typed and sent.
                guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
                browser.select(tab)
                if request["action"] as? String == "summarize" { browser.summarizePage() } else { browser.askAboutPage() }
                if let text = request["text"] as? String {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        browser.assisting?.draft = text
                        browser.assisting?.submit()
                    }
                }
                answer(["open": browser.assisting != nil])
            case "agree":
                browser.assisting?.agree()
                answer(["open": browser.assisting != nil])
            case "state":
                guard let assistant = browser.assisting else { answer(["open": false]); return }
                answer([
                    "open": true, "reading": assistant.reading, "notice": assistant.notice ?? "", "trouble": assistant.trouble ?? "",
                    "addressed": assistant.addressed,
                    "place": assistant.place,
                    "turns": assistant.turns.map { ["question": $0.question ?? "", "answer": $0.answer, "done": $0.done,
                                                     "failed": $0.failed ?? "", "strays": $0.strays] as [String: Any] },
                ])
            case "picture":
                // The panel as it stands, and Settings › AI, drawn off screen
                // to PNGs — no window.
                guard let path = request["path"] as? String else { answer(["error": "ai picture PATH"]); return }
                var made: [String] = []
                func draw<V: View>(_ view: V, _ file: String) {
                    let renderer = ImageRenderer(content: view.padding(20).background(Palette.wash))
                    renderer.scale = 2
                    guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
                    let url = URL(fileURLWithPath: path).appendingPathComponent(file)
                    if (try? png.write(to: url)) != nil { made.append(url.path) }
                }
                if let assistant = browser.assisting { draw(AssistantPanel(browser: browser, assistant: assistant, drawn: true), "ai-panel.png") }
                draw(AISettings(browser: browser, prefs: browser.prefs, drawn: true).frame(width: 440), "ai-settings.png")
                answer(["made": made])
            case "read":
                // What of the page would go to the model, and nothing sent.
                guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
                Task { @MainActor in
                    guard let read = await AIPage.read(tab) else { answer(["error": "nothing to read"]); return }
                    self.aiRead = read
                    answer(["title": read.title, "text": read.text, "links": read.links.count, "cut": read.cut])
                }
            case "check":
                // The last page read, and an answer checked against it.
                guard let read = self.aiRead, let text = request["text"] as? String else {
                    answer(["error": "ai read a page first, then ai check TEXT"]); return
                }
                answer(["strays": AIPage.strays(in: text, from: read)])
            default:
                answer(["error": "ai mock URL | key PROVIDER KEY | ask PROVIDER MODEL TEXT | read ID | check TEXT"])
            }

        case "notifications":
            call.notifications(in: browser)
        case "answer":
            call.answerPrompt(in: browser)
        case "cards":
            call.cards(in: browser)
        case "accounts":
            call.accounts(in: browser)
        case "icons":
            // The column as icons only (SideIcons.swift): "on" turns it on or
            // off as Settings' Icons only does; the answer is every tile the
            // column has drawn — where, in the window from its top-left, and
            // its tooltip — and the pairs among them. Test runs only.
            guard let probe = browser.columnProbe?.tiles else { answer(["error": "icons only works on a --test run"]); return }
            if let on = request["on"] as? Bool { browser.prefs.tabsLayout = on ? .icons : .left }
            // "opened": the titles over the page, as the pointer on the icons
            // opens them (Fold.followIcons), held there for the look.
            if let opened = request["opened"] as? Bool {
                self.iconsHeld = opened
                browser.prefs.iconsOpened = opened
                if !opened { probe.clearTitles() }
            }
            let waits = request["on"] != nil || request["opened"] != nil
            channel.keep(Just(()).delay(for: .milliseconds(waits ? 600 : 0), scheduler: DispatchQueue.main).sink {
                let named = Dictionary(uniqueKeysWithValues: browser.tabs.map { ($0.id, Bench.short($0)) })
                let tiles = probe.frames.compactMap { id, frame -> [String: Any]? in
                    guard let short = named[id] else { return nil }
                    return ["id": short, "frame": [frame.minX, frame.minY, frame.width, frame.height].map(Double.init),
                            "tip": probe.tip(for: id) ?? "", "pair": probe.pairs[id].flatMap { named[$0] } ?? ""]
                }.sorted { (($0["frame"] as? [Double])?[1] ?? 0) < (($1["frame"] as? [Double])?[1] ?? 0) }
                func titled(_ frames: [Tab.ID: CGRect]) -> [[String: Any]] {
                    frames.compactMap { id, frame in
                        guard let short = named[id] else { return nil }
                        return ["id": short, "frame": [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)]
                    }.sorted { (($0["frame"] as? [Double])?[1] ?? 0) < (($1["frame"] as? [Double])?[1] ?? 0) }
                }
                answer([
                    "on": browser.prefs.iconColumn, "layout": browser.prefs.tabsLayout.rawValue,
                    "opened": browser.prefs.iconsOpened,
                    "columnWidth": Double(browser.prefs.columnWidth), "sideWidth": Double(browser.prefs.sideWidth),
                    "tiles": tiles,
                    "titles": titled(probe.titles), "pinTitles": titled(probe.pinTitles),
                    "lights": (browser.window ?? browser.windows.frontWindow).map(Bench.lights(of:)) ?? [],
                ])
            })

        #if DEBUG
        case "applekeeper":
            // The Apple Passwords keeper as a process of its own, holding a
            // made-up helper (Tests/apple_keeper.py): "start" runs one with
            // `program` for a helper, tells it to keep a made-up pairing,
            // left in this test world's own file, and lets go as a quit
            // does. Without it, how the pick-up at launch went. Never the
            // keychain nor Apple's helper. Debug builds in test runs only.
            guard Store.testing, Store.world != nil, #available(macOS 15.4, *),
                  let socket = browser.windows.appleKeeperSocket else {
                answer(["error": "applekeeper is for test runs"]); return
            }
            guard let program = request["start"] as? String else {
                let apple = browser.windows.appleKeeper
                answer(["paired": apple.state == .paired && apple.kept, "picking": apple.pickingUp, "lost": apple.lostKept ?? ""])
                return
            }
            Task { @MainActor in
                let link = KeeperLink(socket: socket, launch: SearchKeeperLaunch(program: URL(fileURLWithPath: program)))
                guard (try? await link.start()) != nil, let helper = await link.identified(within: 10) else {
                    answer(["error": "no keeper: \(UnixSocket.silence(socket))"]); return
                }
                let made = KeptPairing(helper: helper, tid: "made up", base64: false, secret: Data(count: 16),
                                       fillsCodes: false, keeper: Data("made up for the probe".utf8))
                guard browser.windows.appleKeeper.seedTestPairing(made) else { answer(["error": "not written"]); return }
                link.keep(made.keeper)
                link.detach()
                answer(["helper": helper])
            }
        #endif

        case "appleoffer":
            call.appleOffer(in: browser)
        case "fill":
            call.fill(in: browser)
        case "peek":
            call.peek(in: browser)
        case "pull":
            call.pull(in: browser)
        case "magnify":
            call.magnify(in: browser)
        case "wheel":
            call.wheel(in: browser)
        case "topstroke":
            call.topStroke(in: browser)
        case "columnscroll":
            call.scrollColumn(in: browser)
        case "place":
            // A tab put at another place in the row, as a drag would.
            guard let id = request["id"] as? String, let to = request["to"] as? Int,
                  let tab = browser.tabs.first(where: { Bench.short($0) == id && (Store.testing || $0.bench) && !$0.agent })
            else { answer(["error": "place needs a tab id and an index"]); return }
            browser.move(tab, to: to)
            answer(["at": browser.tabs.firstIndex { $0.id == tab.id } ?? -1])

        case "group":
            // Tab groups, as their menus make and change them (TabGroups.swift):
            // a tab into a new group or an existing one, or out; a group
            // folded or opened. Test runs only: it rearranges your tabs.
            guard Store.testing else { answer(["error": "group only works on a --test run"]); return }
            let named = request["name"] as? String ?? ""
            let group = browser.tabGroups.first { $0.name == named || $0.id.uuidString.lowercased().hasPrefix(named.lowercased()) && !named.isEmpty }
            if let id = request["id"] as? String {
                guard let tab = browser.tabs.first(where: { Bench.short($0) == id }) else { answer(["error": "no tab “\(id)” — see tabs"]); return }
                if request["new"] as? Bool == true {
                    let made = browser.addTabGroup(containing: tab)
                    if !named.isEmpty { browser.renameTabGroup(made, to: named) }
                    browser.editingGroupID = nil
                } else if request["out"] as? Bool == true {
                    // Carried out of its group and let go in the row, as the
                    // strip's drop does it: before "before", or at the end.
                    let before = (request["before"] as? String).flatMap { id in browser.tabs.first { Bench.short($0) == id }?.id }
                    browser.move(tab, outOfGroupBefore: before)
                } else if named == "none" {
                    browser.move(tab, toGroup: nil)
                } else if let group {
                    browser.move(tab, toGroup: group.id)
                } else {
                    answer(["error": "no group “\(named)”"]); return
                }
            } else if let colour = request["colour"] as? Int {
                // Colour… from its menu: 0 is None.
                guard let group else { answer(["error": "no group “\(named)”"]); return }
                browser.setTabGroupColour(group.id, to: colour)
            } else if request["fold"] as? Bool == true {
                guard let group else { answer(["error": "no group “\(named)”"]); return }
                browser.toggleTabGroup(group.id)
            } else if request["newTab"] as? Bool == true {
                // New Tab in Group, from its heading's menu.
                guard let group else { answer(["error": "no group “\(named)”"]); return }
                browser.newTab(inGroup: group.id)
            } else if request["close"] as? Bool == true {
                guard let group else { answer(["error": "no group “\(named)”"]); return }
                browser.closeTabGroup(group.id)
            } else if let all = request["all"] as? String {
                // Fold All Groups / Unfold All Groups, from the View menu's
                // item or the space's menu ("via": "view" or "space"), or
                // straight; nothing is shown.
                let title = all == "fold" ? "Fold All Groups" : "Unfold All Groups"
                switch request["via"] as? String {
                case "view":
                    guard let view = NSApp.mainMenu?.items.first(where: { $0.title == "View" })?.submenu else {
                        answer(["error": "no View menu"]); return
                    }
                    view.delegate?.menuNeedsUpdate?(view)
                    view.update()
                    guard let at = view.items.firstIndex(where: { $0.title == title }) else { answer(["error": "no “\(title)” in View"]); return }
                    view.performActionForItem(at: at)
                case "space":
                    let menu = SpaceMenu.menu(for: browser)
                    guard let at = menu.items.firstIndex(where: { $0.title == title }) else { answer(["error": "no “\(title)” in the space's menu"]); return }
                    menu.performActionForItem(at: at)
                default:
                    browser.foldAllGroups(all == "fold")
                }
            }
            func items(_ menu: NSMenu?) -> [[String: Any]] {
                (menu?.items ?? []).filter { $0.title.hasSuffix("All Groups") }.map {
                    ["title": $0.title, "enabled": $0.isEnabled, "key": $0.keyEquivalent,
                     "option": $0.keyEquivalentModifierMask.contains(.option),
                     "command": $0.keyEquivalentModifierMask.contains(.command)] as [String: Any]
                }
            }
            let view = NSApp.mainMenu?.items.first(where: { $0.title == "View" })?.submenu
            view?.delegate?.menuNeedsUpdate?(view!)
            view?.update()
            // ⌘[ and ⌘] as this keyboard types them, beside which the two sit.
            let tabsMenu = NSApp.mainMenu?.items.first(where: { $0.title == "Tabs" })?.submenu
            let brackets = ["Back", "Forward"].map { title in tabsMenu?.items.first { $0.title == title }?.keyEquivalent ?? "" }
            answer(["viewItems": items(view), "spaceItems": items(SpaceMenu.menu(for: browser)), "brackets": brackets,
                    "launching": browser.launching, "active": browser.active.map(Bench.short) ?? "",
                    "on": browser.prefs.usesTabGroups, "groups": browser.tabGroups.map { group in
                ["id": String(group.id.uuidString.prefix(8)).lowercased(), "name": group.name, "collapsed": group.collapsed,
                 "colour": group.colour ?? 0, "tabs": browser.tabs(in: group.id).map(Bench.short)] as [String: Any]
            }])

        case "spreadGroups":
            // A space's groups as its panel draws them (Browser.spreadGroups),
            // an empty one too, which no file holds until a tab is in it.
            // "space", the space's place from 1.
            guard let index = request["space"] as? Int, browser.spaces.indices.contains(index - 1) else {
                answer(["error": "spreadGroups needs a space number"]); return
            }
            answer(["groups": browser.spreadGroups(browser.spaces[index - 1].id).map {
                ["id": $0.id.uuidString, "name": $0.name, "collapsed": $0.collapsed] as [String: Any]
            }])

        case "tospace":
            // Move to Space from a tab's menu, to the Nth space. Test runs only.
            guard Store.testing else { answer(["error": "tospace only works on a --test run"]); return }
            // "group": a group by name, as its menu's Move Group to Space.
            // "pinFolder": a pinned-rows folder by name, as its menu's Move
            // Folder to Space.
            if let name = request["pinFolder"] as? String, let index = request["index"] as? Int,
               browser.spaces.indices.contains(index - 1) {
                guard let folder = browser.pinFolders.first(where: { $0.name == name }) else {
                    answer(["error": "no folder “\(name)”"]); return
                }
                browser.move(pinFolder: folder.id, toSpace: browser.spaces[index - 1].id)
                answer(["space": browser.spaces[index - 1].name, "tabs": browser.tabs.map(Bench.short),
                        "folders": browser.pinFolders.map(\.name)])
                return
            }
            if let name = request["group"] as? String, let index = request["index"] as? Int,
               browser.spaces.indices.contains(index - 1) {
                guard let group = browser.tabGroups.first(where: { $0.name == name }) else {
                    answer(["error": "no group “\(name)”"]); return
                }
                browser.move(group: group.id, toSpace: browser.spaces[index - 1].id)
                answer(["space": browser.spaces[index - 1].name, "tabs": browser.tabs.map(Bench.short),
                        "groups": browser.tabGroups.map(\.name)])
                return
            }
            guard let id = request["id"] as? String, let index = request["index"] as? Int,
                  let tab = browser.tabs.first(where: { Bench.short($0) == id }),
                  browser.spaces.indices.contains(index - 1)
            else { answer(["error": "tospace needs a tab id and a space number"]); return }
            browser.move(tab, toSpace: browser.spaces[index - 1].id)
            answer(["space": browser.spaces[index - 1].name, "tabs": browser.tabs.map(Bench.short)])

        case "window":
            call.window(in: browser)
        case "pages":
            // Pages that WebKit will paint, for `picture`, from a probe started
            // hidden: the app shown again without coming forward, but only
            // once its windows are all off the screen — the browser's own put
            // away, the bench's room far off every screen. Anything of the
            // app's that would show on a screen and the app is hidden again.
            guard Store.testing, let window = browser.window ?? browser.windows.frontWindow else { answer(["error": "pages only works on a --test run"]); return }
            func onScreen(_ w: NSWindow) -> Bool { NSScreen.screens.contains { $0.frame.intersects(w.frame) } }
            if request["on"] as? Bool == true {
                _ = room ?? makeRoom()
                window.orderOut(nil)
                for other in NSApp.windows where other !== room && onScreen(other) { other.orderOut(nil) }
                screens.pagesShown = true
                NSApp.unhideWithoutActivation()
                let showing = NSApp.windows.filter { $0.isVisible && onScreen($0) }
                if !showing.isEmpty {
                    NSApp.hide(nil)
                    answer(["error": "a window would have shown: \(showing.map { "\(type(of: $0))" })"])
                    return
                }
                answer(["pages": true])
            } else {
                NSApp.hide(nil)
                screens.pagesShown = false
                window.orderFront(nil)
                answer(["pages": false])
            }

        case "picture":
            // The whole window as a picture — the app's own drawing, with each
            // page on screen put in as WebKit pictures it — from a probe
            // started hidden, so nothing shows on anybody's screen. For the
            // images on the site.
            guard Store.testing else { answer(["error": "picture only works on a --test run"]); return }
            guard let window = browser.window ?? browser.windows.frontWindow, let frame = window.contentView?.superview,
                  let path = request["path"] as? String, !path.isEmpty
            else { answer(["error": "picture needs a path"]); return }
            func pages(in view: NSView) -> [WKWebView] {
                if let web = view as? WKWebView { return [web] }
                return view.subviews.flatMap(pages)
            }
            // The page, when WebKit paints (see `pages`): the tab's address
            // loaded afresh in a view of its own in the bench's room, sized
            // as the page is, and pictured there.
            if !NSApp.isHidden, request["page"] as? Bool != false, let tab = browser.active, let address = tab.address,
               let live = tab.built, live.window === window {
                let rect = live.convert(live.bounds, to: nil)
                guard let chrome = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { answer(["error": "nothing drawn"]); return }
                frame.cacheDisplay(in: frame.bounds, to: chrome)
                let stand = room ?? makeRoom()
                // The tab's own page by default — as it is, reader view or
                // things hidden included — lent to the room for the picture
                // and handed back; or, with `fresh`, the address loaded anew.
                let fresh = request["fresh"] as? Bool == true
                let home = live.superview
                let homeFrame = live.frame
                let page = fresh ? WKWebView(frame: NSRect(origin: .zero, size: rect.size), configuration: browser.pageServices.configuration()) : live
                if !fresh {
                    live.removeFromSuperview()
                    live.frame = NSRect(origin: .zero, size: rect.size)
                    live.alphaValue = 1
                }
                func giveBack() {
                    guard !fresh else { page.removeFromSuperview(); return }
                    live.removeFromSuperview()
                    live.frame = homeFrame
                    home?.addSubview(live)
                }
                // A window off every screen counts as covered, and WebKit
                // paints nothing it thinks nobody sees; this one is told to
                // paint regardless.
                let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
                if page.responds(to: occlusion) {
                    typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                    unsafeBitCast(page.method(for: occlusion), to: Setter.self)(page, occlusion, false)
                }
                stand.contentView?.addSubview(page)
                if fresh { page.load(URLRequest(url: address)) }
                let settle = request["settle"] as? Double ?? 3
                func whenLoaded(_ tries: Int) {
                    guard page.isLoading, tries > 0 else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
                            page.takeSnapshot(with: nil) { image, _ in
                                giveBack()
                                let drawn = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: chrome.pixelsWide, pixelsHigh: chrome.pixelsHigh,
                                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
                                guard let drawn else { answer(["error": "nothing drawn"]); return }
                                drawn.size = frame.bounds.size
                                NSGraphicsContext.saveGraphicsState()
                                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: drawn)
                                chrome.draw(in: frame.bounds)
                                image?.draw(in: rect)
                                NSGraphicsContext.restoreGraphicsState()
                                do {
                                    try drawn.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                                    answer(["saved": path, "pixels": [drawn.pixelsWide, drawn.pixelsHigh], "page": [Int(rect.minX), Int(frame.bounds.height - rect.maxY), Int(rect.width), Int(rect.height)],
                                            "points": [Int(frame.bounds.width), Int(frame.bounds.height)], "lights": Bench.lights(of: window)])
                                } catch { answer(["error": error.localizedDescription]) }
                            }
                        }
                        return
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { whenLoaded(tries - 1) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { whenLoaded(80) }
                return
            }
            let shown = pages(in: frame).filter { !$0.isHidden && $0.alphaValue > 0 && !$0.frame.isEmpty }
            var taken: [(WKWebView, NSImage)] = []
            var left = shown.count
            func draw() {
                // Each page's picture where the page is, the page itself put
                // aside for the one drawing.
                var covers: [NSImageView] = []
                for (web, image) in taken {
                    let cover = NSImageView(frame: web.frame)
                    cover.image = image
                    cover.imageScaling = .scaleAxesIndependently
                    cover.autoresizingMask = web.autoresizingMask
                    web.superview?.addSubview(cover, positioned: .above, relativeTo: web)
                    web.isHidden = true
                    covers.append(cover)
                }
                frame.layoutSubtreeIfNeeded()
                defer {
                    covers.forEach { $0.removeFromSuperview() }
                    taken.forEach { $0.0.isHidden = false }
                }
                guard let picture = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
                    answer(["error": "nothing drawn"])
                    return
                }
                frame.cacheDisplay(in: frame.bounds, to: picture)
                do {
                    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    answer(["saved": path, "pixels": [picture.pixelsWide, picture.pixelsHigh],
                            "points": [Int(frame.bounds.width), Int(frame.bounds.height)], "lights": Bench.lights(of: window)])
                } catch { answer(["error": error.localizedDescription]) }
            }
            guard left > 0 else { draw(); return }
            for web in shown {
                web.takeSnapshot(with: nil) { image, _ in
                    if let image { taken.append((web, image)) }
                    left -= 1
                    if left == 0 { draw() }
                }
            }

        case "seam":
            // The browser's window told it is in full screen ("fullScreen")
            // or in sight ("visible", with the occlusion notification macOS
            // would post), without AppKit doing either (BenchSeams), and
            // Search left for another app and come back to ("app": "left" or
            // "back"), as its notifications say. "real" undoes the telling.
            // Answers what the window says, the Escapes and full-screen asks
            // that reached it, and the floating video. Hidden test runs only.
            guard Store.testing, NSApp.isHidden else { answer(["error": "seam is for hidden test runs"]); return }
            guard let window = browser.window else { answer(["error": "seam needs the browser's window"]); return }
            let real = request["real"] as? Bool == true
            if real { BenchSeams.restore(window) }
            let simulate = request["fullScreen"] is Bool || request["visible"] is Bool
                || request["count"] is Bool || request["minimized"] is Bool
            let seam = simulate ? BenchSeams.fake(window) : BenchSeams.current(window)
            if !real, let on = request["minimized"] as? Bool { seam?.minimized = on }
            if let on = request["fullScreen"] as? Bool { seam?.fullScreen = on }
            if request["count"] as? Bool == true { seam?.escapes = 0; seam?.toggles = 0 }
            if let on = request["visible"] as? Bool {
                seam?.visible = on
                NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            if request["drawn"] as? Bool == true, let tab = browser.active {
                NativePiP.setOcclusionDetection(tab.web, enabled: false)
            }
            if let on = request["scrolls"] as? Bool { browser.prefs.floatsScrolled = on }
            // "reopen": the Dock icon clicked, AppKit saying whether any
            // window of the app is shown (its value: the floating video's,
            // a download's): whether a browser window is brought. Only asked:
            // a hidden probe's windows are never ordered in.
            var reopens: Bool?
            if let anyShown = request["reopen"] as? Bool { reopens = registry.reopening(anyShown: anyShown) }
            switch request["app"] as? String {
            case "left":
                // The little window off every screen; the page taken for a
                // player's, and drawn as if seen, so its video plays on.
                browser.floater.benchAway = NSPoint(x: -20000, y: -20000)
                if let tab = browser.active {
                    if let host = tab.address?.host() { browser.floater.benchHosts.insert(host) }
                    let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
                    if tab.web.responds(to: occlusion) {
                        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                        unsafeBitCast(tab.web.method(for: occlusion), to: Setter.self)(tab.web, occlusion, false)
                    }
                }
                browser.appLeft()
            case "back": browser.appBack()
            default: break
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (request["wait"] as? Double ?? 0.3)) {
                answer(["fullScreen": window.styleMask.contains(.fullScreen), "visible": window.occlusionState.contains(.visible),
                        "escapes": seam?.escapes ?? 0, "toggles": seam?.toggles ?? 0,
                        "showing": browser.floater.showing, "floating": browser.floating?.uuidString ?? "",
                        "playing": browser.active?.playingVideo ?? false,
                        "past": browser.playback.scrollObservations,
                        "reopens": reopens.map { $0 as Any } ?? NSNull(), "minimized": window.isMiniaturized,
                        // Every window the app has, as AppKit's Dock click,
                        // ⌘` and the Window menu judge them.
                        "windows": NSApp.windows.map { w -> [String: Any] in
                            ["class": "\(type(of: w))", "visible": w.isVisible, "key": w.canBecomeKey, "main": w.canBecomeMain,
                             "menu": !w.isExcludedFromWindowsMenu, "behavior": w.collectionBehavior.rawValue,
                             "level": w.level.rawValue, "mini": w.isMiniaturized, "browser": registry.browser(for: w) != nil,
                             "frame": [w.frame.minX, w.frame.minY, w.frame.width, w.frame.height], "alpha": w.alphaValue]
                        }])
            }

        case "meetpip":
            // Google Meet's own little window (MeetPiP.swift), in a test run
            // only, where it is made but never shown. "state": the windows
            // open and which tabs gave mediaSession Chrome's handler. "eval"
            // (js, n): in the Nth window's page. "tap" (selector, n): a real
            // click there. "close" (n): its close button, as a hand's.
            guard Store.testing else { answer(["error": "meetpip only works on a --test run"]); return }
            let windows = browser.pageServices.meetPanels.all
            let n = request["n"] as? Int ?? 0
            switch request["action"] as? String ?? "state" {
            case "eval":
                guard windows.indices.contains(n), let js = request["js"] as? String else { answer(["error": "no window \(n)"]); return }
                windows[n].web.evaluateJavaScript(js) { value, error in
                    if let error { answer(["error": error.localizedDescription]); return }
                    answer(["value": Bench.plain(value)])
                }
            case "tap":
                guard windows.indices.contains(n), let selector = request["selector"] as? String else { answer(["error": "no window \(n)"]); return }
                let view = windows[n].web
                view.evaluateJavaScript(Bench.locate(selector)) { value, error in
                    guard let point = value as? [Double], point.count == 2, view.window != nil else {
                        answer(["error": error?.localizedDescription ?? "nothing matches \(selector)"]); return
                    }
                    PageHands.click(view, at: point)
                    answer(["ok": true])
                }
            case "close":
                guard windows.indices.contains(n) else { answer(["error": "no window \(n)"]); return }
                windows[n].panel.performClose(nil)
                answer(["open": browser.pageServices.meetPanels.all.count])
            case "shot":
                // A PNG of the Nth window's page, drawn off screen as `shot`
                // draws a tab's: the panel stays where it is, never shown.
                guard windows.indices.contains(n) else { answer(["error": "no window \(n)"]); return }
                let path = (request["path"] as? String) ?? NSTemporaryDirectory() + "search-bench-meetpip-\(n).png"
                shoot(windows[n].web, to: URL(fileURLWithPath: path), width: request["width"] as? Double, channel)
            default:
                answer(["on": browser.prefs.meetPiP, "windows": windows.map(\.state), "active": browser.active.map { Bench.short($0) } ?? "",
                        "armed": (browser.tabs + browser.parkedTabs).filter(\.meetPiPArmed).map(\.id.uuidString),
                        "visibleOnScreen": windows.contains { $0.panel.isVisible }])
            }

        case "cross":
            call.cross(in: browser)
        case "float":
            // The floating window's gestures, handed to it as a trackpad, a
            // wheel or a click would, on screens made up far off the real
            // ones: where a flick, a pull at a side, a dock and a click on
            // the sliver leave it. Test runs only, with the window off every
            // screen (after `film float`, or `float` with action `up`), and
            // nothing shown.
            guard Store.testing else { answer(["error": "float only works on a --test run"]); return }
            // Whether the little window is up, and whose video it holds.
            if request["action"] as? String == "showing" {
                answer(["showing": browser.floater.showing, "floating": browser.floating?.uuidString ?? ""])
                return
            }
            if request["action"] as? String == "up" {
                // The window itself, off every screen, with no video to find:
                // the button and the size are what is under test.
                browser.floater.benchAway = NSPoint(x: -20000, y: -20000)
                browser.floater.lift(NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 247)))
                answer(["showing": browser.floater.showing])
                return
            }
            // Over to another tab (`to`), as ⌃Tab goes, with Float the video
            // on its own deciding whether the active tab's video comes along
            // (idea 1248). Unlike `film float` via "switch", the page is not
            // taken for a player's: the real site's own answer is under test.
            if request["action"] as? String == "leave" {
                guard let to = Bench.find(["id": request["to"] as Any], in: browser) else { answer(["error": "float leave needs `to`, another tab"]); return }
                browser.floater.benchAway = NSPoint(x: -20000, y: -20000)
                if let tab = browser.active {
                    let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
                    if tab.web.responds(to: occlusion) {
                        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                        unsafeBitCast(tab.web.method(for: occlusion), to: Setter.self)(tab.web, occlusion, false)
                    }
                }
                let playing = browser.active?.playingVideo ?? false
                browser.select(to)
                DispatchQueue.main.asyncAfter(deadline: .now() + (request["wait"] as? Double ?? 1.5)) {
                    answer(["showing": browser.floater.showing, "playing": playing,
                            "floating": browser.tabs.first { $0.id == browser.floating }.map(Bench.short) ?? ""])
                }
                return
            }
            // The active tab's video out, as ⇧⌘P lifts it, into the little
            // window off every screen.
            if request["action"] as? String == "lift" {
                browser.floater.benchAway = NSPoint(x: -20000, y: -20000)
                if let tab = browser.active {
                    let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
                    if tab.web.responds(to: occlusion) {
                        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                        unsafeBitCast(tab.web.method(for: occlusion), to: Setter.self)(tab.web, occlusion, false)
                    }
                }
                browser.toggleFloat()
                DispatchQueue.main.asyncAfter(deadline: .now() + (request["wait"] as? Double ?? 1)) {
                    answer(["showing": browser.floater.showing, "floating": browser.tabs.first { $0.id == browser.floating }.map(Bench.short) ?? "",
                            "window": registry.all.firstIndex { $0 === browser }.map { $0 + 1 } ?? 0])
                }
                return
            }
            // The return button, pressed (idea 1177): which window it brings
            // forward, and that it makes none. In a test run nothing is ordered
            // in; the window it would bring is told instead.
            if request["action"] as? String == "return" {
                let owner = registry.all.first { $0.floating != nil }
                let made = registry.all.count, numbers = Set(NSApp.windows.map(\.windowNumber))
                // What the button brought forward before the fix: the app's first window.
                let first = NSApp.windows.first { $0.contentView != nil }
                let firstKind = first.map { w in registry.browser(for: w) === owner ? "owner" : registry.browser(for: w) != nil ? "other browser" : "\(type(of: w))" } ?? "none"
                browser.floater.send(.returnToTab)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let to = browser.floater.returnedTo
                    answer(["showing": browser.floater.showing, "floating": registry.all.contains { $0.floating != nil },
                            "owner": owner.flatMap { o in registry.all.firstIndex { $0 === o }.map { $0 + 1 } } ?? 0,
                            "to": to.flatMap { t in registry.all.firstIndex { $0 === t }.map { $0 + 1 } } ?? 0,
                            "active": (to ?? owner)?.active.map(Bench.short) ?? "",
                            "space": (to ?? owner)?.space.name ?? "",
                            "firstWindow": firstKind,
                            "browsersMade": registry.all.count - made,
                            "windowsMade": NSApp.windows.filter { !numbers.contains($0.windowNumber) && $0.isVisible }.count,
                            "onScreen": NSApp.windows.filter { w in w.isVisible && w.alphaValue > 0 && NSScreen.screens.contains { $0.frame.intersects(w.frame) } }.count])
                }
                return
            }
            guard browser.floater.benchAway != nil,
                  let panel = NSApp.windows.first(where: { "\(type(of: $0))" == "Panel" && $0.isVisible }),
                  let controls = panel.contentView?.subviews.first(where: { "\(type(of: $0))" == "Controls" })
            else { answer(["error": "float needs the floating window up, off screen (film float first)"]); return }
            let screen = NSRect(x: -30000, y: -30000, width: 1440, height: 900)
            if browser.floater.benchScreens == nil { browser.floater.benchScreens = [screen] }
            func state() -> [String: Any] {
                let f = panel.frame
                let first = browser.floater.benchScreens?.first ?? screen
                let made: [[Int]] = (browser.floater.benchScreens ?? []).map { made in
                    [Int(made.minX - first.minX), Int(made.minY - first.minY), Int(made.width), Int(made.height)]
                }
                let x = Int((f.minX - first.minX).rounded()), y = Int((f.minY - first.minY).rounded())
                let shown = Int((f.intersection(first).width / f.width * 100).rounded())
                let buttons = controls.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }.count
                let time = controls.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden }?.stringValue ?? ""
                return ["x": x, "y": y, "width": Int(f.width), "height": Int(f.height), "screens": made, "shown": shown, "buttons": buttons, "time": time]
            }
            // Where it goes on its way, every few milliseconds for a second
            // and a bit: how far out it swings, and where it comes to rest.
            func follow() {
                let first = browser.floater.benchScreens?.first ?? screen
                var xs: [Int] = []
                func look(_ left: Int) {
                    guard channel.pending else { return }
                    xs.append(Int((panel.frame.minX - first.minX).rounded()))
                    guard left > 0 else {
                        var out = state()
                        out["path"] = xs.enumerated().filter { $0.offset % 4 == 0 }.map(\.element)
                        out["least"] = xs.min() ?? 0
                        out["most"] = xs.max() ?? 0
                        answer(out)
                        return
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { look(left - 1) }
                }
                look(130)
            }
            // A scroll event whose fingers went `way` on screen, as the
            // window reads it, whatever the Mac's scrolling direction.
            func scroll(_ way: CGVector, phase: Int64, continuous: Bool) -> NSEvent? {
                func make(_ dx: Double, _ dy: Double) -> NSEvent? {
                    guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: continuous ? .pixel : .line, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)
                    else { return nil }
                    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
                    if continuous {
                        cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
                        cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
                    } else {
                        cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(dy))
                        cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(dx))
                    }
                    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                    return NSEvent(cgEvent: cg)
                }
                guard let probe = make(1, 1) else { return nil }
                let sign: CGFloat = probe.isDirectionInvertedFromDevice ? 1 : -1
                let perX = sign * probe.scrollingDeltaX, perY = -sign * probe.scrollingDeltaY
                guard perX != 0, perY != 0 else { return nil }
                return make(Double(way.dx / perX), Double(way.dy / perY))
            }
            let args = request["args"] as? [Double] ?? []
            switch request["action"] as? String {
            case "screens":
                // One made-up screen, or two side by side.
                browser.floater.benchScreens = request["two"] as? Bool == true
                    ? [screen, screen.offsetBy(dx: screen.width, dy: 0)] : [screen]
                answer(state())
            case "place":
                guard args.count == 2 else { answer(["error": "float place X Y"]); return }
                let first = browser.floater.benchScreens?.first ?? screen
                panel.setFrameOrigin(NSPoint(x: first.minX + args[0], y: first.minY + args[1]))
                answer(state())
            case "swipe":
                // Fingers down, DX, DY on screen in STEPS moves MS apart, up.
                guard args.count >= 2 else { answer(["error": "float swipe DX DY [STEPS] [MS]"]); return }
                let steps = max(1, Int(args.count > 2 ? args[2] : 10))
                let gap = (args.count > 3 ? args[3] : 16) / 1000
                let step = CGVector(dx: args[0] / Double(steps), dy: args[1] / Double(steps))
                if let down = scroll(.zero, phase: 1, continuous: true) { controls.scrollWheel(with: down) }
                func move(_ n: Int) {
                    guard n < steps else {
                        if let up = scroll(.zero, phase: 4, continuous: true) { controls.scrollWheel(with: up) }
                        follow()
                        return
                    }
                    if let e = scroll(step, phase: 2, continuous: true) { controls.scrollWheel(with: e) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + gap) { move(n + 1) }
                }
                move(0)
            case "wheel":
                guard args.count == 2, let e = scroll(CGVector(dx: args[0], dy: args[1]), phase: 0, continuous: false)
                else { answer(["error": "float wheel DX DY"]); return }
                controls.scrollWheel(with: e)
                follow()
            case "offer":
                browser.floater.minimizes = request["on"] as? Bool ?? true
                answer(state())
            case "minimize":
                browser.floater.benchTuck()
                follow()
            case "click":
                let middle = NSPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let e = NSEvent.mouseEvent(with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                     pressure: type == .leftMouseUp ? 0 : 1) else { continue }
                    if type == .leftMouseDown { controls.mouseDown(with: e) } else { controls.mouseUp(with: e) }
                }
                follow()
            case "drag":
                // The pointer over the window, then pressed at X, Y from its
                // bottom left, pulled DX, DY and let go. `time` is the one
                // shown just before that.
                guard args.count == 4 else { answer(["error": "float drag X Y DX DY"]); return }
                func press(_ type: NSEvent.EventType, _ n: Double) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: NSPoint(x: args[0] + args[2] * n, y: args[1] + args[3] * n), modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
                }
                guard let down = press(.leftMouseDown, 0), let half = press(.leftMouseDragged, 0.5),
                      let whole = press(.leftMouseDragged, 1), let up = press(.leftMouseUp, 1)
                else { answer(["error": "float drag made no events"]); return }
                controls.mouseEntered(with: down)
                // The page has said how long the video is by then.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    controls.mouseDown(with: down)
                    controls.mouseDragged(with: half)
                    controls.mouseDragged(with: whole)
                    let shown = state()["time"] ?? ""
                    controls.mouseUp(with: up)
                    answer(state().merging(["time": shown]) { $1 })
                }
            default:
                answer(state())
            }

        case "rate":
            frameProbe.rate(request, in: browser, reply: channel)

        case "animating":
            // What in the window keeps animating while nothing else moves:
            // every layer carrying a Core Animation animation, and whether
            // it is shown — none of it, nor any layer over it, hidden or
            // wholly transparent — and runs for ever, as a loading tab's
            // ring does. A shown one draws the window again at every frame
            // for as long as it runs (idea 847). Test runs only.
            guard Store.testing else { answer(["error": "animating only works on a --test run"]); return }
            guard let root = (browser.window ?? browser.windows.frontWindow)?.contentView?.superview?.layer
            else { answer(["error": "no window"]); return }
            var found: [[String: Any]] = []
            func walk(_ layer: CALayer, shown: Bool) {
                let shown = shown && !layer.isHidden && layer.opacity > 0
                if let keys = layer.animationKeys(), !keys.isEmpty {
                    let forever = keys.contains { key in
                        guard let animation = layer.animation(forKey: key) else { return false }
                        return animation.repeatCount > 1e6 || animation.repeatDuration > 1e6 || animation.duration > 1e6
                    }
                    let place = layer.convert(layer.bounds, to: root)
                    found.append(["keys": keys, "shown": shown, "forever": forever,
                                  "x": Int(place.minX), "y": Int(place.minY),
                                  "width": Int(place.width), "height": Int(place.height)])
                }
                for sublayer in layer.sublayers ?? [] { walk(sublayer, shown: shown) }
            }
            walk(root, shown: true)
            answer(["animations": found,
                    "shownForever": found.filter { $0["shown"] as? Bool == true && $0["forever"] as? Bool == true }.count])

        case "film" where ["float", "land"].contains(request["action"] as? String ?? ""):
            frameProbe.film(request, in: browser, reply: channel)

        case "layershot":
            // The window's layers as Core Animation holds them, without
            // asking any view to draw: what was last handed to the window
            // server, stale or not (film, by drawing the views afresh, shows
            // what they would draw now). "frames" pictures "every" seconds
            // apart; after the first, "action": "space" (⌃N to "index"),
            // "swipe" (two fingers, "dx"). "stage": the window first staged
            // off every screen (FoldFrames.stage), so it is drawn and its
            // glides run at the display's pace. Test runs, hidden, only.
            guard Store.testing, NSApp.isHidden else { answer(["error": "layershot is for hidden test runs"]); return }
            guard let window = browser.window, let root = window.contentView?.superview, let top = root.layer,
                  let path = request["path"] as? String else { answer(["error": "layershot needs the window and a path"]); return }
            if request["stage"] as? Bool == true, !FoldFrames.stage(window) { answer(["error": "the window would have shown"]); return }
            let atLanding = request["action"] as? String == "space" && request["atLanding"] as? Bool == true
            let count = min(60, max(1, request["frames"] as? Int ?? 10))
            let every = min(1, max(0.005, request["every"] as? Double ?? 1.0 / 60))
            let scale = window.backingScaleFactor
            let started = CACurrentMediaTime()
            var shots: [[String: Any]] = []
            var pictures: [(Int, CGImage)] = []
            func finish() {
                for (at, image) in pictures {
                    let file = path + String(format: "-%02d.png", at)
                    if let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
                       (try? data.write(to: URL(fileURLWithPath: file))) != nil { shots[at]["file"] = file }
                }
                answer(["frames": shots, "scale": Double(scale)])
            }
            func capture() {
                let size = top.bounds.size
                // The column's side: the window's first 420 points across,
                // or with "wide" all of it.
                let across = request["wide"] as? Bool == true ? size.width : min(size.width, 420)
                let w = Int(across * scale), h = Int(size.height * scale)
                let shot: [String: Any] = ["t": Int((CACurrentMediaTime() - started) * 1000), "space": browser.space.name]
                if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    ctx.scaleBy(x: scale, y: scale)
                    top.render(in: ctx)
                    // Written once the filming is over.
                    if let image = ctx.makeImage() { pictures.append((shots.count, image)) }
                }
                shots.append(shot)
            }
            func take(_ index: Int) {
                guard index < count else { return finish() }
                capture()
                if index == 0 {
                    switch request["action"] as? String {
                    case "fold": browser.toggleFold()
                    case "peek": browser.peek(true)
                    case "unpeek": browser.peek(false)
                    case "space":
                        if atLanding {
                            // The preview requires a glide even on a Mac using Reduce Motion.
                            let reduced = browser.prefs.motion.testReduceMotion
                            browser.prefs.motion.testReduceMotion = false
                            var watch: AnyCancellable?
                            // @Published sends before the change. Picture the layers already
                            // drawn for the incoming space while the old one is still active.
                            watch = browser.$spaceID.dropFirst().first().sink { _ in
                                watch = nil
                                capture()
                                DispatchQueue.main.async {
                                    window.contentView?.layoutSubtreeIfNeeded()
                                    window.displayIfNeeded()
                                    capture()
                                    browser.prefs.motion.testReduceMotion = reduced
                                    finish()
                                }
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                                guard watch != nil else { return }
                                watch = nil
                                browser.prefs.motion.testReduceMotion = reduced
                                answer(["error": "space did not change"])
                            }
                        }
                        // Slid in through the map, as on screen.
                        browser.windows.swipes.glidesHidden = true
                        browser.switchSpace(index: (request["index"] as? Int ?? 1) - 1)
                        browser.windows.swipes.glidesHidden = false
                        if atLanding { return }
                    case "swipe":
                        let dx = request["dx"] as? Double ?? -160
                        browser.windows.swipes.start(for: browser)
                        browser.windows.swipes.began()
                        for step in 0..<8 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) / 60) { browser.windows.swipes.moved(along: dx / 8) }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0 / 60) { browser.windows.swipes.ended() }
                    default: break
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + every) { take(index + 1) }
            }
            take(0)

        case "film":
            // The whole window, title bar and lights included, drawn every few
            // hundredths of a second while something animates — what a person
            // would see of it, from a probe started hidden that nobody sees.
            // The lights' own slide is a Core Animation one, which a drawing
            // doesn't show: where they are is reported beside each frame.
            guard Store.testing else { answer(["error": "film only works on a --test run"]); return }
            guard let window = browser.window ?? browser.windows.frontWindow, let frame = window.contentView?.superview,
                  let path = request["path"] as? String, !path.isEmpty
            else { answer(["error": "film needs something to do and a path"]); return }
            if request["action"] as? String == "select", Bench.find(request, in: browser) == nil {
                answer(Bench.missing(request)); return
            }
            let count = min(60, max(1, request["frames"] as? Int ?? 14))
            let every = min(0.5, max(0.01, request["every"] as? Double ?? 0.03))
            // The column's corner — the lights, the pins, the first rows — is
            // what moves; the whole window would take longer to draw than a
            // frame lasts. Written out once the filming is over.
            // With "bottom", the column's foot instead; with "whole", all of it.
            let corner = request["whole"] as? Bool == true ? frame.bounds
                : request["bottom"] as? Bool == true
                ? NSRect(x: 0, y: 0, width: min(380, frame.bounds.width), height: 200)
                : NSRect(x: 0, y: frame.bounds.height - 460, width: min(380, frame.bounds.width), height: 460)
            // The pages under it take a third of a second each to draw into a
            // picture, longer than the whole animation: they sit the filming
            // out, and come back after.
            func pages(in view: NSView) -> [NSView] { view is WKWebView ? [view] : view.subviews.flatMap(pages) }
            let resting = pages(in: frame).filter { !$0.isHidden }
            resting.forEach { $0.isHidden = true }
            var shots: [[String: Any]] = []
            var pictures: [NSBitmapImageRep] = []
            let started = CACurrentMediaTime()
            func take(_ index: Int) {
                guard index < count else {
                    resting.forEach { $0.isHidden = false }
                    for (index, picture) in pictures.enumerated() {
                        let file = path + String(format: "-%02d.png", index)
                        if let data = picture.representation(using: .png, properties: [:]),
                           (try? data.write(to: URL(fileURLWithPath: file))) != nil { shots[index]["file"] = file }
                    }
                    answer(["frames": shots])
                    return
                }
                var shot: [String: Any] = ["t": Int((CACurrentMediaTime() - started) * 1000)]
                if let picture = frame.bitmapImageRepForCachingDisplay(in: corner) {
                    frame.cacheDisplay(in: corner, to: picture)
                    pictures.append(picture)
                }
                if let bar = Fold.titlebar(in: browser.windows.frontWindow) {
                    let moved = bar.layer?.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0
                    let lifted = bar.layer?.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat ?? 0
                    shot["lights"] = ["hidden": bar.isHidden, "x": Int(moved.rounded()), "y": Int(lifted.rounded()),
                                      "flipped": bar.superview?.isFlipped ?? false]
                }
                shots.append(shot)
                DispatchQueue.main.asyncAfter(deadline: .now() + every) { take(index + 1) }
            }
            take(0)
            switch request["action"] as? String {
            case "peek": browser.peek(true)
            case "unpeek": browser.peek(false)
            case "fold": browser.toggleFold()
            // The foot's button that lays every space out (SpacesSpread.swift).
            case "spread": browser.toggleSpacesSpread()
            // A panel dragged onto another's place (SpreadDrop): "from" and
            // "to", the spaces' places from 1.
            // A panel's name double-clicked and typed over (SpreadPanel):
            // "index", the space's place from 1, and "name".
            case "spreadRename":
                if let index = request["index"] as? Int, browser.spaces.indices.contains(index - 1) {
                    browser.renameFromSpread(browser.spaces[index - 1].id, to: request["name"] as? String ?? "")
                }
            // A panel's icon double-clicked and one picked from its list
            // (SpaceMenu.icons): "index", the space's place from 1, and
            // "icon", the item's name as the list shows it.
            case "spreadIcon":
                if let index = request["index"] as? Int, browser.spaces.indices.contains(index - 1) {
                    SpaceMenu.pickIcon(request["icon"] as? String ?? "", for: browser.spaces[index - 1], in: browser)
                }
            // A tab carried from one panel to another's (SpreadDrop): "from"
            // and "to", the spaces' places from 1, and "tab", the tab's
            // place on the "from" panel, from 1, blank tabs left out as the
            // panel leaves them out.
            case "spreadTab":
                let spaces = browser.spaces
                if let from = request["from"] as? Int, let to = request["to"] as? Int, let at = request["tab"] as? Int,
                   spaces.indices.contains(from - 1), spaces.indices.contains(to - 1) {
                    let source = spaces[from - 1].id
                    let row = (source == browser.spaceID ? browser.tabs : browser.parked[source]?.tabs ?? []).filter { !$0.isBlank }
                    if row.indices.contains(at - 1) {
                        browser.moveFromSpread(row[at - 1].id, from: source, to: spaces[to - 1].id)
                    }
                }
            // A tab carried over another on its own panel (SpreadDrop): "space",
            // the space's place from 1, and "from" and "to", the two tabs'
            // places on the panel, from 1, blank tabs left out.
            case "spreadOrder":
                let spaces = browser.spaces
                if let index = request["space"] as? Int, spaces.indices.contains(index - 1),
                   let from = request["from"] as? Int, let to = request["to"] as? Int {
                    let space = spaces[index - 1].id
                    let row = (space == browser.spaceID ? browser.tabs : browser.parked[space]?.tabs ?? []).filter { !$0.isBlank }
                    if row.indices.contains(from - 1), row.indices.contains(to - 1) {
                        browser.reorderInSpread(row[from - 1].id, onto: row[to - 1].id, in: space)
                    }
                }
            // A tab's cross on its panel (SpreadRow): "space", the space's
            // place from 1, and "tab", the tab's place on the panel, from 1,
            // blank tabs left out.
            case "spreadClose":
                let spaces = browser.spaces
                if let index = request["space"] as? Int, spaces.indices.contains(index - 1), let at = request["tab"] as? Int {
                    let space = spaces[index - 1].id
                    let row = (space == browser.spaceID ? browser.tabs : browser.parked[space]?.tabs ?? []).filter { !$0.isBlank }
                    if row.indices.contains(at - 1) { browser.closeFromSpread(row[at - 1].id, in: space) }
                }
            // A space's groups on its panel (SpreadGroupHeading): "op" is
            // add, rename ("name"), toggle, order (onto group "onto"), carry
            // (to space "to"), or into, with "space" the space's
            // place from 1 and "group" the group's place on the panel from 1;
            // into carries tab "tab" of space "from" (places from 1, blanks
            // left out) onto the group's heading.
            case "spreadGroup":
                let spaces = browser.spaces
                guard let index = request["space"] as? Int, spaces.indices.contains(index - 1) else { break }
                let space = spaces[index - 1].id
                let groups = browser.spreadGroups(space)
                let group = (request["group"] as? Int).flatMap { groups.indices.contains($0 - 1) ? groups[$0 - 1].id : nil }
                switch request["op"] as? String {
                case "add": browser.addGroupInSpread(space)
                case "rename": if let group { browser.renameGroupInSpread(group, in: space, to: request["name"] as? String ?? "") }
                case "toggle": if let group { browser.toggleGroupInSpread(group, in: space) }
                // Its heading carried along its own panel onto group "onto"'s
                // (place on the panel from 1).
                case "order":
                    if let group, let onto = request["onto"] as? Int, groups.indices.contains(onto - 1) {
                        browser.reorderGroupInSpread(group, onto: groups[onto - 1].id, in: space)
                    }
                // Its heading carried onto space "to"'s panel (place from 1).
                case "carry":
                    if let group, let to = request["to"] as? Int, spaces.indices.contains(to - 1) {
                        browser.moveGroup(group, from: space, toSpace: spaces[to - 1].id)
                    }
                case "into":
                    if let group, let from = request["from"] as? Int, spaces.indices.contains(from - 1), let at = request["tab"] as? Int {
                        let source = spaces[from - 1].id
                        let row = (source == browser.spaceID ? browser.tabs : browser.parked[source]?.tabs ?? []).filter { !$0.isBlank }
                        if row.indices.contains(at - 1) { browser.groupFromSpread(row[at - 1].id, from: source, into: group, in: space) }
                    }
                default: break
                }
            case "spreadMove":
                let spaces = browser.spaces
                if let from = request["from"] as? Int, let to = request["to"] as? Int,
                   spaces.indices.contains(from - 1), spaces.indices.contains(to - 1) {
                    browser.moveSpaceInSpread(spaces[from - 1].id, onto: spaces[to - 1].id)
                }
            // The column let go at a width, as its edge is (sidebar.doorsUp).
            case "width": browser.prefs.sideWidth = CGFloat(request["width"] as? Double ?? Double(Metrics.side))
            case "select": if let tab = Bench.find(request, in: browser) { browser.select(tab, taking: true) }
            case "swipe":
                // Two fingers along the column, a step every frame for the
                // first eight, then let go: the next space coming in, as a
                // hand brings it (dx, default -160).
                let dx = request["dx"] as? Double ?? -160
                browser.windows.swipes.start(for: browser)
                browser.windows.swipes.began()
                for step in 0..<8 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + every * Double(step)) {
                        browser.windows.swipes.moved(along: dx / 8)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + every * 8) { browser.windows.swipes.ended() }
            case "space":
                // ⌃N to the Nth space ("index", from 1), as the key makes it,
                // slid in as on screen.
                browser.windows.swipes.glidesHidden = true
                browser.switchSpace(index: (request["index"] as? Int ?? 1) - 1)
                browser.windows.swipes.glidesHidden = false
            default: break
            }

        case "strip":
            // The row of tabs across the top, drawn off screen at a width,
            // with what the browser has now — for what the row looks like
            // without a window on anybody's screen.
            // "appearance": "light" or "dark" rather than the Mac's. With it
            // come where each group's band was drawn, piece by piece
            // (GroupBand): the heading or tab under it and the piece itself,
            // [minX, maxX] in the row, by group. And every title drawn: what
            // it says, how wide it was laid out, and what of it is left once
            // cut as SwiftUI cuts it ("visible"), by tab and line. And where
            // each tab of the run was laid out, [minX, maxX] ("items").
            guard let path = request["path"] as? String else { answer(["error": "strip needs a path"]); return }
            let width = request["width"] as? Double ?? 1100
            let drawing = TabStripDrawing()
            let host = NSHostingView(rootView: TabBar(browser: browser).frame(width: width, height: browser.prefs.stripHeight).background(Palette.ground)
                .environment(\.stripDrawing, drawing))
            host.frame = NSRect(x: 0, y: 0, width: width, height: Double(browser.prefs.stripHeight))
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            switch request["appearance"] as? String {
            case "dark": window.appearance = NSAppearance(named: .darkAqua)
            case "light": window.appearance = NSAppearance(named: .aqua)
            default: window.appearance = NSApp.effectiveAppearance
            }
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            channel.keep(Just(()).delay(for: .milliseconds(300), scheduler: DispatchQueue.main).sink {
                defer { window.contentView = nil }
                guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
                host.cacheDisplay(in: host.bounds, to: picture)
                var bands: [String: [[String: Any]]] = [:]
                for (piece, drawn) in drawing.bands.sorted(by: { $0.value.band.minX < $1.value.band.minX }) {
                    let id = String(drawn.group.uuidString.prefix(8)).lowercased()
                    let name = piece == drawn.group ? "heading" : String(piece.uuidString.prefix(8)).lowercased()
                    bands[id, default: []].append(["piece": name,
                                                   "item": [Double(drawn.item.minX), Double(drawn.item.maxX)],
                                                   "band": [Double(drawn.band.minX), Double(drawn.band.maxX)],
                                                   "height": Double(drawn.band.height)])
                }
                let titles: [[String: Any]] = drawing.titles.sorted { $0.key < $1.key }.map { key, drawn in
                    let parts = key.split(separator: "/")
                    return ["tab": String(parts[0]), "line": String(parts.last ?? ""), "text": drawn.text,
                            "width": Double(drawn.width), "shown": drawn.shown,
                            "visible": Self.cut(drawn.text, to: drawn.width, size: drawn.size,
                                                medium: drawn.medium, middle: drawn.middle)]
                }
                let items = Dictionary(drawing.items.map { id, rect in
                    (String(id.uuidString.prefix(8)).lowercased(), [Double(rect.minX), Double(rect.maxX)])
                }, uniquingKeysWith: { first, _ in first })
                do {
                    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    answer(["saved": path, "bands": bands, "titles": titles, "items": items])
                } catch { answer(["error": error.localizedDescription]) }
            })

        case "pdf":
            // The page on screen as File › Export as PDF… makes it, without
            // a save panel. A test path only: a real browser never lets the
            // bench write a file chosen behind its person's back.
            guard Store.testing else { answer(["error": "pdf only works on a --test run"]); return }
            guard let path = request["path"] as? String, !path.isEmpty else {
                answer(["error": "pdf needs a path"])
                return
            }
            guard let tab = browser.active else { answer(["error": "page wasn't exported"]); return }
            let file = URL(fileURLWithPath: path)
            channel.keep(browser.exportPDF(tab, to: file).sink { [weak channel] worked in
                channel?.send(worked ? ["saved": file.path] : ["error": "page wasn't exported"])
            })

        case "devtools":
            call.developerTools(in: browser)
        case "update":
            call.update(in: browser)
        case "consent":
            // The mark the Settings switch leaves (see Consent), in this test
            // world's own account: given, then granted or revoked if asked.
            guard Store.testing else { answer(["error": "consent only works on a --test run"]); return }
            let before = approval.given
            switch request["action"] as? String {
            case "grant": approval.grant()
            case "revoke": approval.revoke()
            default: break
            }
            answer(["before": before, "after": approval.given])

        case "clientcert":
            call.clientCertificate(in: browser)
        case "fold":
            // The strip or the column as it comes out over the page once
            // folded (see Fold.swift), drawn off screen over red: whatever of
            // the page would show through it shows red. `picture` can't say —
            // it lays the page's own picture over everything drawn above it.
            guard Store.testing else { answer(["error": "fold only works on a --test run"]); return }
            guard let path = request["path"] as? String else { answer(["error": "fold needs a path"]); return }
            guard browser.folded, browser.peeking else { answer(["error": "fold and peek first: ui folded on, ui peek on"]); return }
            let width = request["width"] as? Double ?? 1100
            let size = NSSize(width: width, height: browser.prefs.sidebar ? 500 : 120)
            let host = NSHostingView(rootView: ZStack(alignment: .topLeading) {
                Color.red
                Fold(browser: browser, prefs: browser.prefs)
            }.frame(width: size.width, height: size.height))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSApp.effectiveAppearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
                host.cacheDisplay(in: host.bounds, to: picture)
                do {
                    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    answer(["saved": path])
                } catch { answer(["error": error.localizedDescription]) }
                window.contentView = nil
            }

        case "little":
            // A small window for a link, made without being shown (see
            // Little.swift); then kept into the row, or closed.
            switch request["what"] as? String ?? "" {
            case "keep": registry.littleWindows.all.last?.keep()
            case "keepIn":
                // A space picked from the menu beside Open in.
                guard let text = request["space"] as? String, let id = UUID(uuidString: text) else {
                    answer(["error": "little keepIn needs a space"]); return
                }
                registry.littleWindows.all.last?.keep(in: id)
            case "spaces":
                // The list under Open in's chevron, out or put away.
                if request["open"] as? Bool == false { registry.littleWindows.all.last?.spaces.close() } else { registry.littleWindows.all.last?.spaces.open = true }
            case "escape":
                // Escape on the newest one, as its key monitor has it.
                guard let little = registry.littleWindows.all.last,
                      let event = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: little.windowNumber,
                        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                        isARepeat: false, keyCode: 53)
                else { answer(["error": "little escape needs a small window"]); return }
                _ = registry.littleWindows.handle(event)
            case "picture":
                // The newest one's window drawn to a PNG at `path`: its line
                // and the list, if out; the page itself may draw blank.
                guard let little = registry.littleWindows.all.last, let path = request["path"] as? String,
                      let view = little.contentView else { answer(["error": "little picture needs a small window and a path"]); return }
                view.layoutSubtreeIfNeeded()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    guard let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { answer(["error": "nothing drawn"]); return }
                    view.cacheDisplay(in: view.bounds, to: picture)
                    do {
                        try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        answer(["saved": path])
                    } catch { answer(["error": error.localizedDescription]) }
                }
                return
            case "close": registry.littleWindows.all.last?.close()
            case "state": break
            case "look": break
            case "go":
                guard let text = request["url"] as? String, let url = URL(string: text) else {
                    answer(["error": "little go needs an address"]); return
                }
                registry.littleWindows.all.last?.tab.go(to: url)
            case "key":
                // ⌘ and a key on the newest one's page, as the app hands it
                // on: the small windows' key monitor, then the page. A hidden
                // window is never key, so a posted press would go elsewhere.
                // The menu bar is left out: what it would do is not checked.
                guard let little = registry.littleWindows.all.last, let page = little.tab.built,
                      let chars = request["chars"] as? String, let code = request["code"] as? Int,
                      let event = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: .command,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: little.windowNumber,
                        context: nil, characters: chars, charactersIgnoringModifiers: chars,
                        isARepeat: false, keyCode: UInt16(code))
                else { answer(["error": "little key needs a small window, chars and code"]); return }
                page.window?.makeFirstResponder(page)
                // One the page leaves unused WebKit sends back through the
                // app, where the small windows' monitor has it a second time.
                if let passed = registry.littleWindows.handle(event) { page.keyDown(with: passed) }
            case "js":
                // Run in the newest one's page, with that page given the
                // keyboard, as a click into it would.
                guard let tab = registry.littleWindows.all.last?.tab, let js = request["js"] as? String else {
                    answer(["error": "little js needs a small window and js"]); return
                }
                tab.web.window?.makeFirstResponder(tab.web)
                tab.web.evaluateJavaScript(js) { value, error in
                    if let error { answer(["error": error.localizedDescription]); return }
                    answer(["value": Bench.plain(value)])
                }
                return
            case "lift":
                // A tab already in the row, into a small window (see
                // Browser.openInLittleWindow). `id` is the bench's short id,
                // looked for in every window, lifted by the window it is in.
                let found = request["id"] == nil ? browser.active.map { (browser, $0) }
                    : registry.all.lazy.compactMap { owner in Bench.find(request, in: owner).map { (owner, $0) } }.first
                guard let (owner, tab) = found else { answer(["error": "no tab to lift"]); return }
                owner.openInLittleWindow(tab)
            default:
                guard let text = request["what"] as? String, let url = URL(string: text) else { answer(["error": "little needs a url, keep or close"]); return }
                registry.littleWindows.show(url, for: browser, front: false)
            }
            // Its own switcher (⌃Tab in a small window): the moons by
            // address, the planet's tabs as the bench names them.
            let sw = registry.littleWindows.switcher
            func address(_ id: Tab.ID?) -> String {
                guard let id else { return "" }
                if let little = registry.littleWindows.holding(id) { return little.tab.address?.absoluteString ?? "" }
                return browser.tabs.first { $0.id == id }.map { Bench.short($0) } ?? ""
            }
            answer([
                "switcher": [
                    "visible": sw.visible, "selected": address(sw.selectedID),
                    "candidates": sw.candidates.map { address($0) },
                    "moons": sw.moons.map { address($0) },
                ] as [String: Any],
                "screens": registry.littleWindows.all.map { $0.tab.screens ?? 0 },
                "activeID": browser.activeID.map { String($0.uuidString.prefix(8)).lowercased() } ?? "",
                "fronted": address(registry.littleWindows.fronted),
                // What ⌘P in one printed (#2548).
                "printed": address(registry.littleWindows.printed),
                "littles": registry.littleWindows.all.map { $0.tab.address?.absoluteString ?? "" },
                // Darken pages in each (#2368): darkened, and how its site was seen.
                "littlesDusked": registry.littleWindows.all.map { $0.tab.dusked },
                "littlesSeen": registry.littleWindows.all.map { $0.tab.duskNative.map { $0 ? "dark" : "light" } ?? "" },
                // What each one's view has loaded: a tab only waiting to wake has none.
                "pages": registry.littleWindows.all.map { $0.tab.built?.url?.absoluteString ?? "" },
                // Each one's space chosen for it, "" for none (see Links.open).
                "space": registry.littleWindows.all.map { $0.chosenSpace?.uuidString ?? "" },
                // What the newest one's Open in says, and the spaces its menu lists.
                "openIn": registry.littleWindows.all.last.map { $0.spaces.choices(home: $0.home).label } ?? "",
                "spacesOut": registry.littleWindows.all.last?.spaces.open ?? false,
                "openInOthers": registry.littleWindows.all.last.map { $0.spaces.choices(home: $0.home).others.map(\.name) } ?? [],
                "said": registry.littleWindows.all.last?.said ?? "",
                "zoom": registry.littleWindows.all.last?.tab.built.map { Double($0.pageZoom) } ?? 0,
                "failures": registry.littleWindows.all.map { $0.tab.failure ?? "" },
                // Private tabs left out of a real run's, as in `tabs`.
                "tabs": browser.tabs.filter { Store.testing || !$0.shy }
                    .map { ($0.pin != nil ? "PIN " : "") + ($0.address?.host() ?? "blank") },
                "active": browser.active.flatMap { Store.testing || !$0.shy ? $0.address?.host() : nil } ?? "",
            ])

        case "applescript":
            call.appleScript(windows: registry)
        case "launcher":
            call.launcher(in: browser, windows: registry)
        case "chooser":
            call.chooser(in: browser)
        case "site":
            call.site(in: browser)
        case "picked":
            // Tabs picked in the column moved together (MovePicked.swift,
            // idea 1092): into a pin folder or a group by the tab menu
            // ("via": "menu") or by a drag of `id` let go there ("via":
            // "drag"), and ⌘Z's undo of it. Test runs only.
            guard Store.testing else { answer(["error": "picked only works on a --test run"]); return }
            func find(_ key: String) -> Tab? {
                guard let ref = (request[key] as? String)?.lowercased(), !ref.isEmpty else { return nil }
                return browser.tabs.first { $0.id.uuidString.lowercased().hasPrefix(ref) }
            }
            let named = request["name"] as? String ?? ""
            let drag = request["via"] as? String == "drag"
            switch request["action"] as? String ?? "state" {
            case "folder":
                let into: UUID?
                if named == "none" { into = nil }
                else if let folder = browser.pinFolders.first(where: { $0.name == named }) { into = folder.id }
                else { answer(["error": "no folder “\(named)”"]); return }
                if drag {
                    guard let tab = find("id") else { answer(["error": "a drag needs id"]); return }
                    browser.movePin(tab, to: PinTree.Place(folder: into, anchor: find("anchor")?.id,
                                                           after: request["after"] as? Bool ?? false))
                } else {
                    browser.movePins(browser.pickedTabs, into: into)
                }
            case "newFolder":
                // New Folder with N Pins.
                let picked = browser.pickedTabs
                guard let first = picked.first else { answer(["error": "nothing picked"]); return }
                browser.undoableMove {
                    if let made = browser.newPinFolder(named: named.isEmpty ? "New Folder" : named, holding: first, rename: false) {
                        browser.movePins(picked, into: made)
                    }
                }
            case "group":
                if drag {
                    guard let tab = find("id"), let group = browser.tabGroups.first(where: { $0.name == named }) else {
                        answer(["error": "a drag needs id and a group's name"]); return
                    }
                    browser.move(tab, toGroup: GroupDropTarget(group: group.id, member: find("member")?.id,
                                                               after: request["after"] as? Bool ?? false))
                } else if request["new"] as? Bool == true {
                    guard let id = browser.addTabGroup(containing: browser.pickedTabs) else { answer(["error": "nothing picked"]); return }
                    if !named.isEmpty { browser.renameTabGroup(id, to: named) }
                    // "naming": left with its name ready to be typed, as the menu leaves it.
                    if request["naming"] as? Bool != true { browser.editingGroupID = nil }
                } else if named == "none" {
                    browser.move(browser.pickedTabs, toGroup: nil)
                } else if let group = browser.tabGroups.first(where: { $0.name == named }) {
                    browser.move(browser.pickedTabs, toGroup: group.id)
                } else {
                    answer(["error": "no group “\(named)”"]); return
                }
            case "undo":
                browser.undoMove()
            case "state":
                break
            default:
                answer(["error": "picked: state, folder, newFolder, group or undo"]); return
            }
            let folders = browser.pinFolders, groups = browser.tabGroups
            answer([
                "row": browser.tabs.map { Bench.short($0) },
                "folderOf": Dictionary(browser.tabs.filter { $0.pin != nil }.map {
                    (Bench.short($0), $0.pinFolder.flatMap { id in folders.first { $0.id == id }?.name } ?? "")
                }, uniquingKeysWith: { a, _ in a }),
                "groupOf": Dictionary(browser.tabs.filter { $0.pin == nil }.map {
                    (Bench.short($0), $0.groupID.flatMap { id in groups.first { $0.id == id }?.name } ?? "")
                }, uniquingKeysWith: { a, _ in a }),
                "groups": groups.map(\.name),
                "folders": folders.map(\.name),
                "selected": browser.pickedTabs.map { Bench.short($0) },
                "canUndo": browser.canUndoMove,
            ])

        case "pinfolder":
            // Folders in pinned rows (PinFolders.swift), as the setting,
            // the menus and a drag make and change them, and the rows read
            // back as drawn. Test runs only: it rearranges your pins.
            guard let probe = browser.columnProbe else { answer(["error": "pinfolder only works on a --test run"]); return }
            let folders = browser.pinFolders
            func named(_ key: String) -> PinFolder? {
                guard let name = request[key] as? String, !name.isEmpty else { return nil }
                return folders.first { $0.name == name } ?? folders.first { $0.id.uuidString.lowercased().hasPrefix(name.lowercased()) }
            }
            func pinned(_ key: String) -> Tab? {
                guard let ref = (request[key] as? String)?.lowercased(), !ref.isEmpty else { return nil }
                return browser.tabs.first { $0.id.uuidString.lowercased().hasPrefix(ref) }
            }
            func state(_ extra: [String: Any] = [:]) -> [String: Any] {
                let now = browser.pinFolders
                let name = { (id: UUID?) -> Any in id.flatMap { id in now.first { $0.id == id }?.name } ?? NSNull() }
                var out: [String: Any] = [
                    "setting": browser.prefs.pinFolders, "rows": browser.prefs.showsPinRows,
                    "drawsFolders": browser.showsPinFolderRows,
                    "folders": now.map { ["id": $0.id.uuidString, "name": $0.name, "parent": name($0.parent),
                                          "collapsed": $0.collapsed, "depth": PinTree.depth(of: $0.id, in: now),
                                          "feed": $0.feed?.absoluteString ?? NSNull(),
                                          "items": ($0.items ?? []).map { [$0.title, $0.link.absoluteString] },
                                          "failed": browser.windows.liveFolders.failed.contains($0.id)] as [String: Any] },
                    // kind, depth, title, folded: what the column draws.
                    "lines": browser.pinRowLines().map(\.described),
                    // The rows in the order the row (and pins.json) keeps them.
                    "order": browser.listedPins.map { [Bench.short($0), $0.name ?? $0.title, name($0.pinFolder)] },
                    "saved": browser.windows.pins.defs(browser.spaceID).filter { $0.listed == true }.map { [$0.title, name($0.folder)] },
                ]
                for (key, value) in extra { out[key] = value }
                return out
            }
            switch request["action"] as? String ?? "state" {
            case "state":
                break
            case "on":
                // Pinned rows with it, which it means nothing without.
                browser.prefs.listsPins = true
                browser.prefs.pinFolders = true
                browser.pinsChanged(in: browser.spaceID)
            case "off":
                browser.prefs.pinFolders = false
            case "pin":
                // A tab pinned as a row, ready for a folder.
                guard let tab = pinned("id") else { answer(Bench.missing(request)); return }
                if tab.pin == nil { browser.pin(tab, listed: true) } else if !tab.listed { browser.setListed(tab, true) }
            case "new":
                // New Folder, holding a pin (its menu's) or inside a folder
                // (a folder's menu's New Folder Inside).
                let tab = pinned("id")
                if request["id"] != nil, tab == nil { answer(Bench.missing(request)); return }
                guard let made = browser.newPinFolder(named: request["name"] as? String ?? "New Folder",
                                                      in: named("in")?.id, holding: tab, rename: false)
                else { answer(["error": "no folder can be made there"]); return }
                answer(state(["made": made.uuidString])); return
            case "move":
                // Move to Folder, or with "anchor" where a drag lets it go.
                guard let tab = pinned("id") else { answer(Bench.missing(request)); return }
                let into: UUID?
                if request["folder"] as? String == "none" { into = nil }
                else if let folder = named("folder") { into = folder.id }
                else { answer(["error": "no folder “\(request["folder"] as? String ?? "")”"]); return }
                guard browser.takesFolder(tab) else { answer(["error": "only a pinned row of this space goes in a folder"]); return }
                browser.movePin(tab, into: into, anchor: pinned("anchor")?.id, after: request["after"] as? Bool ?? false)
            case "fold", "open":
                guard let folder = named("name") else { answer(["error": "no folder “\(request["name"] as? String ?? "")”"]); return }
                browser.setPinFolderFolded(folder.id, request["action"] as? String == "fold")
            case "peek":
                // A folded folder's peek (FolderPeek.swift): why it would not
                // open now and the pages it lists; "setting" turns its switch
                // first, and "open" clicks the row at that place.
                if let on = request["setting"] as? Bool { browser.prefs.pinFolderPeek = on }
                guard let folder = named("name") else { answer(["error": "no folder “\(request["name"] as? String ?? "")”"]); return }
                let pages = browser.folderPeek(folder.id)
                var out: [String: Any] = ["peekOn": browser.prefs.pinFolderPeek, "peek": pages.map(Bench.short),
                                          "refusal": browser.popovers.folderPeek.refusal(folder.id, in: browser) ?? ""]
                if let at = request["open"] as? Int {
                    guard pages.indices.contains(at) else { answer(["error": "nothing at \(at) in that folder's peek"]); return }
                    browser.popovers.folderPeek.open(pages[at], in: browser)
                    out["front"] = browser.active.map(Bench.short) ?? NSNull()
                }
                answer(state(out)); return
            case "rename":
                guard let folder = named("name"), let to = request["to"] as? String else { answer(["error": "rename needs NAME TO"]); return }
                browser.renamePinFolder(folder.id, to: to)
            case "nest":
                guard let folder = named("name") else { answer(["error": "no folder “\(request["name"] as? String ?? "")”"]); return }
                let parent = request["parent"] as? String == "none" ? nil : named("parent")?.id
                guard request["parent"] as? String == "none" || parent != nil else { answer(["error": "no parent folder"]); return }
                guard PinTree.canMove(folder.id, into: parent, in: folders) else { answer(["error": "too deep, or inside itself"]); return }
                browser.movePinFolder(folder.id, into: parent)
            case "delete":
                guard let folder = named("name") else { answer(["error": "no folder “\(request["name"] as? String ?? "")”"]); return }
                browser.deletePinFolder(folder.id)
            case "live":
                // New Live Folder… with its address typed (LiveFolders.swift):
                // fetched, and the folder made from what it said.
                guard let url = Feed.address(request["url"] as? String ?? "") else { answer(["error": "live needs a url"]); return }
                let parent = named("in")?.id
                Task { @MainActor in
                    switch await browser.windows.liveFolders.reader.load(url) {
                    case .success(let read):
                        if let made = browser.newLiveFolder(read, in: parent) { answer(state(["made": made.uuidString])) }
                        else { answer(state(["error": "a private window keeps no folders"])) }
                    case .failure(let problem): answer(state(["error": problem.said(url)]))
                    }
                }
                return
            case "refresh":
                // Refresh in a live folder's menu; answered once it is back.
                guard let folder = named("name"), folder.isLive else { answer(["error": "no live folder “\(request["name"] as? String ?? "")”"]); return }
                let refreshed = browser.windows.liveFolders.refresh(folder.id, in: browser.spaceID)
                channel.keep(refreshed.firstSignal(within: 30).sink { answer(state()) })
                return
            case "openitem":
                // A live folder's post clicked: its page in a new tab.
                guard let folder = named("name"), let title = request["title"] as? String,
                      let item = folder.items?.first(where: { $0.title == title })
                else { answer(["error": "no post “\(request["title"] as? String ?? "")” in that folder"]); return }
                browser.openFeedItem(item)
                answer(state(["opened": item.link.absoluteString, "front": browser.active.map { ["pinned": $0.pin != nil] } ?? NSNull()]))
                return
            case "drawn":
                // The column drawn off screen, as `column` draws it, and the
                // lines it drew read back: kind, depth, title, folded.
                // "roomy": Settings › Appearance › Roomier tabs first.
                if let roomy = request["roomy"] as? Bool { browser.prefs.roomyTabs = roomy }
                let width = Double(browser.prefs.columnWidth)
                let host = NSHostingView(rootView: SideBar(browser: browser, prefs: browser.prefs).frame(width: width, height: 800))
                host.frame = NSRect(x: 0, y: 0, width: width, height: 800)
                let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = host
                probe.drawnPinLines = []
                probe.drawnPinFrames = [:]
                host.layoutSubtreeIfNeeded()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    host.layoutSubtreeIfNeeded()
                    // Each line's kind, title and drawn height, in order.
                    let heights = browser.pinRowLines().map { line -> [Any] in
                        let kind = line.described
                        return [kind[0], kind[2], probe.drawnPinFrames[line.id].map { Double($0.height) } ?? NSNull()]
                    }
                    answer(state(["drawn": probe.drawnPinLines, "heights": heights,
                                  "row": Double(browser.prefs.sideRow), "roomy": browser.prefs.roomyTabs]))
                    window.contentView = nil
                }
                return
            case "carry":
                // A folder carried by its heading and let go, as the column's
                // drag does it: the column drawn off screen, the place worked
                // out from where its lines were drawn (PinTree.folderPlace),
                // and the folder moved there. "over": a folder's name or a
                // pin's id; "part": "top" (its upper third) or "middle"; or
                // "at": "above" or "below" every line.
                guard let folder = named("name") else { answer(["error": "no folder “\(request["name"] as? String ?? "")”"]); return }
                let width = Double(browser.prefs.columnWidth)
                let host = NSHostingView(rootView: SideBar(browser: browser, prefs: browser.prefs).frame(width: width, height: 2000))
                host.frame = NSRect(x: 0, y: 0, width: width, height: 2000)
                let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = host
                probe.drawnPinFrames = [:]
                host.layoutSubtreeIfNeeded()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    host.layoutSubtreeIfNeeded()
                    defer { window.contentView = nil }
                    let lines = browser.pinRowLines()
                    let measured = lines.compactMap { line -> (line: PinTree.Line, frame: CGRect)? in
                        guard let rect = probe.drawnPinFrames[line.id] else { return nil }
                        switch line {
                        case .folder(let folder, let depth): return (.folder(folder, depth: depth), rect)
                        case .pin(let tab, let depth): return (.pin(tab.id, depth: depth), rect)
                        case .item(let item, let folder, let depth): return (.item(item, folder: folder, depth: depth), rect)
                        }
                    }
                    var owners: [UUID: UUID?] = [:]
                    for line in lines { if case .pin(let tab, _) = line { owners[tab.id] = tab.everywhere ? nil : tab.pinFolder } }
                    let y: CGFloat
                    switch request["at"] as? String {
                    case "above": y = (measured.first?.frame.minY ?? 0) - 4
                    case "below": y = (measured.last?.frame.maxY ?? 0) + 4
                    default:
                        let over = named("over")?.id ?? pinned("over")?.id
                        guard let over, let rect = probe.drawnPinFrames[over] else {
                            answer(["error": "nothing drawn for “\(request["over"] as? String ?? "")”"]); return
                        }
                        y = request["part"] as? String == "top" ? rect.minY + 2 : rect.midY + 2
                    }
                    let place = PinTree.folderPlace(y: y, lines: measured, folders: browser.pinFolders,
                                                    pinFolder: owners, carrying: folder.id)
                    if let place { browser.movePinFolder(folder.id, to: place) }
                    let name = { (id: UUID?) -> Any in id.flatMap { id in browser.pinFolders.first { $0.id == id }?.name } ?? NSNull() }
                    answer(state(["place": place.map { ["parent": name($0.parent), "before": name($0.before)] as [String: Any] } ?? NSNull()]))
                }
                return
            default:
                answer(["error": "pinfolder: state|on|off|pin|new|move|fold|open|rename|nest|delete|live|refresh|openitem|drawn|carry"]); return
            }
            answer(state())

        case "column":
            // The column of tabs, drawn off screen at its width, with what the
            // browser has now — the rows, the card for a new space, the dots.
            guard Store.testing else { answer(["error": "column only works on a --test run — it would picture your tabs"]); return }
            guard let path = request["path"] as? String else { answer(["error": "column needs a path"]); return }
            let height = request["height"] as? Double ?? 600
            let width = Double(browser.prefs.columnWidth)
            let host = NSHostingView(rootView: SideBar(browser: browser, prefs: browser.prefs).frame(width: width, height: height))
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSApp.effectiveAppearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
                host.cacheDisplay(in: host.bounds, to: picture)
                do {
                    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    answer(["saved": path])
                } catch { answer(["error": error.localizedDescription]) }
                window.contentView = nil
            }

        case "profile":
            // The profiles (see Profiles.swift), for a test of what one keeps
            // apart. Test runs only: it makes and deletes profiles and windows.
            guard Store.testing else { answer(["error": "profile only works on a --test run"]); return }
            let profiles = browser.directory.profiles
            let named = (request["name"] as? String).flatMap { name in profiles.list.first { $0.name == name } }
            switch request["action"] as? String ?? "list" {
            case "new":
                let made = profiles.add(named: request["name"] as? String ?? "Test")
                answer(["id": made.id.uuidString, "home": made.home.uuidString])
                return
            case "window":
                // A window of the profile, made while the app stays hidden.
                guard let named else { answer(["error": "no such profile"]); return }
                registry.open(profile: named.id)
            case "rename":
                guard let named, let to = request["to"] as? String else { answer(["error": "rename needs name and to"]); return }
                profiles.rename(named.id, to: to)
            case "delete":
                guard let named else { answer(["error": "no such profile"]); return }
                profiles.delete(named.id)
            case "history":
                // This window's profile's history, newest first.
                answer(["profile": profiles.profile(browser.profileID).name,
                        "history": browser.history.everything().map { $0.url.absoluteString },
                        "offers": browser.history.suggestions(for: request["typed"] as? String ?? "").map { $0.url.absoluteString }])
                return
            default: break
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                answer([
                    "profiles": profiles.list.map { profile -> [String: Any] in
                        ["name": profile.name, "id": profile.id.uuidString, "home": profile.home.uuidString,
                         "spaces": browser.directory.spaces(of: profile.id).map(\.name),
                         "store": browser.directory.websites.profile(profile.id).identifier?.uuidString ?? "default"]
                    },
                    "window": profiles.profile(browser.profileID).name,
                    "spaces": browser.spaces.map(\.name),
                    "badge": profiles.several,
                    "erasing": browser.defaults.stringArray(forKey: "spaces.erasing") ?? [],
                    // The space names the dot has shown after a switch, in order.
                    "namesShown": self.spaceNames,
                ])
            }

        case "space":
            call.space(in: browser)
        case "split":
            splitCommand(request, browser: browser, channel)

        #if DEBUG
        case "local-markdown":
            MarkdownProbe.run(request, in: browser, channel)
        #endif

        case "welcome":
            call.welcome(in: browser)
        case "ui":
            call.interface(in: browser)
        case "sidepanel":
            call.sidePanel(in: browser)
        case "popups":
            // The windows a tab's page was refused, as its sign offers them
            // (BlockedPopups.swift), and the sites allowed. open (newest is
            // 0), allow and remove do what the sign and Settings › Privacy
            // do: test runs only, they open tabs and change settings.
            let action = request["action"] as? String ?? "state"
            guard Store.testing || ["state", "sites"].contains(action) else {
                answer(["error": "popups \(action) only works on a --test run"]); return
            }
            let sites: () -> [String: Any] = { ["allowed": browser.prefs.popupSites.sorted()] }
            if action == "sites" { answer(sites()); return }
            if action == "remove" {
                guard let site = request["site"] as? String else { answer(["error": "popups remove needs a site"]); return }
                browser.prefs.popupSites.remove(site)
                answer(sites()); return
            }
            guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            let state: () -> [String: Any] = {
                [
                    "blocked": tab.blockedPopups.map { $0.url?.absoluteString ?? "" },
                    "openable": tab.blockedPopups.map { BlockedPopups.openable($0.url) != nil },
                    "sign": !tab.blockedPopups.isEmpty,
                    "site": BlockedPopups.site(of: tab.pageAddress) ?? "",
                    "allowed": browser.prefs.popupSites.sorted(),
                    "tabAllowed": tab.popupSites.sorted(),
                ]
            }
            switch action {
            case "state": answer(state())
            case "open":
                let index = request["index"] as? Int ?? 0
                let newest = Array(tab.blockedPopups.reversed())
                guard newest.indices.contains(index) else { answer(["error": "no blocked pop-up \(index)"]); return }
                let opened = browser.openBlocked(newest[index], from: tab)
                var reply = state()
                if let opened {
                    reply["opened"] = describe(opened)
                    reply["openedOpener"] = opened.opener?.uuidString ?? ""
                }
                answer(reply)
            case "allow":
                browser.allowPopups(from: tab)
                answer(state())
            default:
                answer(["error": "popups state|open|allow|remove|sites"])
            }

        case "sitestyle":
            call.siteStyle(in: browser)
        case "extensions", "ext-add", "ext-crx", "ext-fetches", "ext-folder", "ext-safari", "ext-press", "ext-remove", "ext-reload", "ext-page", "ext-popup", "ext-menu", "ext-pin", "ext-shot", "ext-answer", "ext-check", "ext-enable", "ext-private", "ext-sites", "capture", "capture-stop":
            guard #available(macOS 15.4, *) else {
                answer(["error": "extensions need macOS 15.4"])
                return
            }
            extensionCommand(verb, request, browser: browser, channel)

        default:
            answer(["error": "unknown command “\(verb)”", "commands": [
                "tabs", "open", "cookies", "go", "openmark", "tiles", "close", "wait", "sleep", "select", "text", "nowplaying", "agent", "kept", "eval", "picturemenu", "click", "type", "submit", "shot", "snap", "probe", "key", "textcheck", "resize", "hit", "pointer", "film", "float", "window", "pages", "picture", "pdf", "place", "group", "tospace", "field", "bookmark", "marks", "menu", "keyeq", "fill", "pin", "middle", "windows", "alive", "quit", "towindow", "news", "pull", "magnify", "wheel", "notches", "space", "split", "strip", "column", "fold", "consent", "devtools", "update", "site", "little", "ui", "import", "import-preview", "import-file", "import-file-start", "import-file-status", "import-file-cancel", "remove-folder", "passwords", "accounts", "find", "answer", "visible", "seam", "ai", "notifications", "popups", "suggest", "translate", "profile", "settings",

                "tabs", "open", "cookies", "go", "openmark", "tiles", "close", "wait", "sleep", "select", "text", "nowplaying", "player", "agent", "eval", "click", "type", "submit", "shot", "snap", "probe", "key", "textcheck", "resize", "hit", "pointer", "film", "float", "window", "pages", "picture", "pdf", "place", "group", "tospace", "field", "bookmark", "marks", "menu", "keyeq", "fill", "pin", "middle", "windows", "alive", "quit", "towindow", "news", "pull", "magnify", "wheel", "notches", "space", "split", "strip", "column", "fold", "consent", "devtools", "update", "site", "little", "ui", "import", "import-preview", "import-file", "import-file-start", "import-file-status", "import-file-cancel", "remove-folder", "passwords", "accounts", "find", "answer", "visible", "seam", "ai", "notifications", "popups", "suggest", "translate", "profile", "settings",
            ]])
        }
    }

    /// Constructed only after authorization, target selection and the
    /// visible-window checks. Commands receive the selected window or
    /// instruments separately. They have no access to the listening socket.
    @MainActor
    struct Invocation {
        let request: [String: Any]
        let channel: AutomationReply

        fileprivate init(request: [String: Any], channel: AutomationReply) {
            self.request = request
            self.channel = channel
        }
    }


    /// A small model bridge for offline split regressions. The browser model is
    /// the system under test; this command is deliberately unavailable in the
    /// browser somebody is using because its actions move and close tabs.
    /// Where a page lent to the recording pill was before, for `recording`.
    private var lentFrom: [ObjectIdentifier: WeakView] = [:]
    final class WeakView {
        weak var view: NSView?
        init(_ view: NSView?) { self.view = view }
    }

    /// The view a `split mouse … to: view` press landed on, for the rest of it.
    private weak var pressed: NSView?

    private func splitCommand(
        _ request: [String: Any],
        browser: Browser,
        _ channel: AutomationReply
    ) {
        let answer = channel.send
        guard Store.testing else {
            answer(["error": "split only works on a --test run"])
            return
        }

        func reply(_ extra: [String: Any] = [:]) {
            answer(splitState(browser).merging(extra) { _, new in new })
        }
        func tab(_ field: String = "id") -> Tab? {
            guard let id = request[field] as? String else { return nil }
            return Bench.find(["id": id], in: browser)
        }

        switch request["action"] as? String ?? "state" {
        case "state":
            reply()

        case "enabled":
            guard let on = request["on"] as? Bool else { answer(["error": "split enabled needs on"]); return }
            browser.prefs.splitView = on
            reply()

        case "group":
            guard let page = tab() else { answer(["error": "split group needs id"]); return }
            if let id = (request["group"] as? String).flatMap(UUID.init) {
                browser.move(page, toGroup: id)
            } else if request["group"] as? String == "none" {
                browser.move(page, toGroup: nil)
            } else {
                _ = browser.addTabGroup(containing: page)
            }
            reply()

        case "collapse":
            guard let id = (request["group"] as? String).flatMap(UUID.init) else {
                answer(["error": "split collapse needs group UUID"]); return
            }
            browser.toggleTabGroup(id)
            reply()

        case "step":
            browser.step(request["direction"] as? Int ?? 1)
            reply()

        case "moveSpace":
            guard let page = tab(), let id = (request["spaceID"] as? String).flatMap(UUID.init) else {
                answer(["error": "split moveSpace needs id and spaceID"]); return
            }
            channel.keep(browser.move(page, toSpace: id).sink { [weak self, weak channel, weak browser] moved in
                guard let self, let browser, moved else {
                    channel?.send(["error": "split moveSpace did not move the tab"])
                    return
                }
                channel?.send(self.splitState(browser))
            })

        case "moveWindow":
            guard let page = tab() else { answer(["error": "split moveWindow needs id"]); return }
            let target = (request["targetWindow"] as? Int).flatMap { n in
                browser.windows.all.indices.contains(n - 1) ? browser.windows.all[n - 1] : nil
            }
            browser.moveToWindow(page, target)
            reply(["windows": browser.windows.all.count])

        case "rows":
            reply(["rows": browser.allRows().mapValues { row in
                ["tabs": row.tabs.count, "splits": row.splits.count, "active": row.active] as [String: Any]
            }])

        case "mouse":
            guard let window = browser.window,
                  let points = request["points"] as? [[Double]], !points.isEmpty,
                  points.allSatisfy({ $0.count == 2 }) else {
                answer(["error": "split mouse needs two or more [x,y] window points"]); return
            }
            // "hold": the button stays down after the last point; "resume":
            // it was already down, so the first point is a drag — a drag in
            // two calls, looked at in between. "clicks": 2 for a double-click.
            let hold = request["hold"] as? Bool == true
            let resume = request["resume"] as? Bool == true
            let clicks = request["clicks"] as? Int ?? 1
            let direct = request["to"] as? String == "view"
            for (index, coordinates) in points.enumerated() {
                let type: NSEvent.EventType = index == 0 && !resume ? .leftMouseDown
                    : index == points.count - 1 && !hold ? .leftMouseUp : .leftMouseDragged
                let point = NSPoint(x: coordinates[0], y: Double(window.frame.height) - coordinates[1])
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: index, clickCount: clicks,
                    pressure: type == .leftMouseUp ? 0 : 1
                ) else { continue }
                // Through the app, as a hand's arrive, one turn of the run
                // loop apart: its monitors see them, though a hidden window
                // hands them to no view. "view": straight to the view under
                // the press instead, as `tap` does, for what the view itself
                // does with them.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02 * Double(index)) {
                    guard direct else { NSApp.sendEvent(event); return }
                    if type == .leftMouseDown {
                        let root = window.contentView?.superview
                        self.pressed = root.flatMap { $0.hitTest($0.convert(point, from: nil)) }
                    }
                    switch type {
                    case .leftMouseDown: self.pressed?.mouseDown(with: event)
                    case .leftMouseDragged: self.pressed?.mouseDragged(with: event)
                    default: self.pressed?.mouseUp(with: event)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02 * Double(points.count) + 0.4) { reply() }

        case "open":
            guard let url = (request["url"] as? String).flatMap(URL.init(string:)) else {
                answer(["error": "split open needs a URL"])
                return
            }
            let source = request["from"] == nil ? browser.active : tab("from")
            let page = browser.open(url, foreground: request["foreground"] as? Bool ?? true,
                                    atEnd: request["atEnd"] as? Bool ?? false, from: source)
            reply(["resultID": Bench.short(page)])

        case "private":
            if let url = (request["url"] as? String).flatMap(URL.init(string:)) {
                browser.openShy(url)
            } else {
                browser.newShyTab()
            }
            reply()

        case "bench":
            guard let url = (request["url"] as? String).flatMap(URL.init(string:)) else {
                answer(["error": "split bench needs a URL"])
                return
            }
            let page = browser.benchOpen(url)
            house(page)
            reply(["resultID": Bench.short(page)])

        case "start":
            browser.startSplit()
            reply()

        case "pair":
            guard let dragged = tab(), let target = tab("with") else {
                answer(["error": "split pair needs id and with"])
                return
            }
            let side = request["side"] as? String ?? "left"
            guard let edge = TabSplit.Edge(rawValue: side) else {
                answer(["error": "split pair side must be left, right, top or bottom"])
                return
            }
            // "whole": on that edge of the whole split, as a drop on the page does.
            browser.pair(dragged, with: target, on: edge, whole: request["whole"] as? Bool ?? false)
            reply()

        case "focus", "select":
            guard let page = tab() else { answer(["error": "split focus needs id"]); return }
            if request["action"] as? String == "select" { browser.select(page, taking: true) }
            else { browser.focusPane(page) }
            reply()

        case "detach":
            guard let page = tab() else { answer(["error": "split detach needs id"]); return }
            browser.detachSplit(page)
            reply()

        case "fraction":
            guard let pair = request["split"] as? String,
                  let id = UUID(uuidString: pair),
                  let fraction = request["fraction"] as? Double
            else { answer(["error": "split fraction needs split UUID and fraction"]); return }
            browser.setSplitFraction(id, fraction: fraction)
            reply()

        case "close":
            guard let page = tab() else { answer(["error": "split close needs id"]); return }
            browser.close(page)
            reply()

        case "closeTab":
            // Close Tab as a hand asks for it — ⌘W, the row's cross, its
            // menu — where a tab in a group is put away (Browser.closeTab).
            guard let page = tab() else { answer(["error": "split closeTab needs id"]); return }
            browser.closeTab(page)
            reply()

        case "newTab":
            reply(["resultID": Bench.short(browser.newTab())])

        case "launch":
            // ⌘T as the key asks for it, the floating field and all.
            browser.launch()
            reply()

        case "reopen":
            browser.reopen()
            reply()

        case "insert":
            guard let url = (request["url"] as? String).flatMap(URL.init(string:)),
                  let index = request["index"] as? Int
            else { answer(["error": "split insert needs URL and index"]); return }
            // Its window's store, not the space last in front's (#2276).
            let page = Tab(services: browser.pageServices, shy: browser.privateWindow, configuration: browser.pageServices.configuration(shy: browser.privateWindow, space: browser.spaceID))
            browser.prepare(page)
            browser.insert(page, at: index)
            page.go(to: url)
            reply(["resultID": Bench.short(page)])

        case "move":
            guard let page = tab(), let index = request["to"] as? Int else {
                answer(["error": "split move needs id and to"])
                return
            }
            browser.move(page, to: index)
            reply()

        case "drop":
            guard let page = tab() else { answer(["error": "split drop needs id"]); return }
            browser.dropTabIntoStrip(page, before: tab("before"))
            reply()

        case "clear":
            // The line's Clear, with the pinned rows on (Browser.clearTabs).
            browser.clearTabs()
            reply()

        case "space":
            switch request["spaceAction"] as? String {
            case "new": browser.addSpace(named: request["name"] as? String ?? "Split test")
            case "go":
                guard let id = (request["spaceID"] as? String).flatMap(UUID.init) else {
                    answer(["error": "split space go needs a UUID"])
                    return
                }
                browser.switchSpace(to: id)
            default:
                answer(["error": "split space action must be new or go"])
                return
            }
            reply()

        case "sleep":
            guard let page = tab() else { answer(["error": "split sleep needs id"]); return }
            channel.keep(browser.sleep(page).sink { result in reply(["sleepResult": result]) })

        case "age":
            // As if the tab had been left `seconds` ago (see Closing.swift).
            guard let page = tab() ?? browser.parkedTabs.first(where: { Bench.short($0) == request["id"] as? String }),
                  let seconds = request["seconds"] as? Double else {
                answer(["error": "split age needs id and seconds"])
                return
            }
            page.touch(at: Date().addingTimeInterval(-seconds))
            page.letGo = nil
            reply()

        case "name":
            // Named, or its name taken away with none.
            guard let page = tab() else { answer(["error": "split name needs id"]); return }
            page.name = request["name"] as? String
            reply()

        case "tidy":
            browser.closeLeftAlone()
            // Each close waits for the page to say it holds nothing typed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { reply() }

        case "save":
            browser.writeSession(now: true)
            // And pins.json, which goes by the file writer: a test reads it
            // the moment this answers, and a busy machine can leave it behind.
            browser.windows.journals.writer.drain()
            reply()

        case "closeOthers":
            guard let page = tab() else { answer(["error": "split closeOthers needs id"]); return }
            browser.closeOthers(but: page)
            reply()
        case "keys":
            // The keys handed to a page's view, as the key-view loop would.
            guard let page = tab(), let web = page.built, let window = web.window else {
                answer(["error": "split keys needs the id of a page on screen"]); return
            }
            window.makeFirstResponder(web)
            reply()
        case "motion":
            // The pictures moving on the stage now (see PaneStage.animate).
            func stage(in view: NSView) -> PaneStage? {
                if let stage = view as? PaneStage { return stage }
                for sub in view.subviews { if let found = stage(in: sub) { return found } }
                return nil
            }
            guard let root = browser.window?.contentView?.superview, let found = stage(in: root) else {
                answer(["error": "no split stage in this window"]); return
            }
            if let index = request["drag"] as? Int, let to = request["to"] as? [Double], to.count == 2 {
                found.dragDivider(index, to: CGPoint(x: to[0], y: to[1]))
                found.layoutSubtreeIfNeeded()
            }
            reply(["motion": found.motionNow, "dividers": found.dividerFrames, "pages": found.pageFrames,
                   "stage": [Double(found.bounds.width), Double(found.bounds.height)]])
        case "pose":
            // A card as a page's question would put up, with no page waiting
            // on it: a page that asks is held by WebKit until it is answered,
            // and a picture of the window would wait on it too.
            guard let page = tab() else { answer(["error": "split pose needs id"]); return }
            browser.paneQuestions.append(PaneQuestion(
                tab: page.id, host: request["host"] as? String ?? "example.com",
                message: request["message"] as? String ?? "", kind: .confirm,
                connect: { $0.sink { _ in } }
            ))
            reply()
        case "answer":
            // The first question the page asked, answered as its card would.
            guard let page = tab(), let question = browser.paneQuestions.first(where: { $0.tab == page.id }) else {
                answer(["error": "split answer needs the id of a page with a question"]); return
            }
            browser.answer(question, ok: request["ok"] as? Bool ?? true, text: request["text"] as? String)
            reply()
        case "add":
            // Tabs › Add Page to Split View: an empty page beside the one
            // with the keys, while the split on screen has room.
            browser.addPaneToSplit()
            reply()
        case "leave":
            // A tab menu's Remove from Split View: this page out, the
            // others together (of two, both apart).
            guard let page = tab() else { answer(["error": "split leave needs id"]); return }
            browser.leaveSplit(page, inRow: true)
            reply()
        case "sizes":
            guard let pair = request["split"] as? String, let id = UUID(uuidString: pair),
                  let sizes = request["sizes"] as? [Double]
            else { answer(["error": "split sizes needs split UUID and sizes"]); return }
            browser.setSplitSizes(id, sizes, across: request["across"] as? [Double])
            reply()
        case "moveIn":
            // A page's capsule › Move Left (by -1) or Move Right (by 1).
            guard let page = tab(), let step = request["by"] as? Int else { answer(["error": "split moveIn needs id and by"]); return }
            browser.moveInSplit(page, by: step)
            reply()
        case "hover":
            // The pointer come to rest over the middle of this page, as the
            // stage hears it move there; with no id, gone from the pages.
            // Handed to the stage itself: a hidden window passes no moves on.
            func stage(in view: NSView) -> PaneStage? {
                if let stage = view as? PaneStage { return stage }
                for sub in view.subviews { if let found = stage(in: sub) { return found } }
                return nil
            }
            guard let window = browser.window, let root = window.contentView?.superview, let found = stage(in: root) else {
                answer(["error": "no split stage in this window"]); return
            }
            let page = tab()
            let point = page?.built.map { web in web.convert(NSPoint(x: web.bounds.midX, y: web.bounds.midY), to: nil) } ?? .zero
            guard let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ) else { answer(["error": "split hover made no event"]); return }
            if page == nil { found.mouseExited(with: event) } else { found.mouseMoved(with: event) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { reply() }
        case "swap": browser.swapSplit(); reply()
        case "even": browser.evenSplit(); reply()
        case "closeBoth": browser.closeSplit(); reply()
        case "dismiss": browser.dismiss(); reply()
        case "side":
            browser.focusPane(onLeft: request["left"] as? Bool ?? true)
            reply()
        case "openIn":
            guard let page = tab() else { answer(["error": "split openIn needs id"]); return }
            browser.openInSplit(page)
            reply()
        case "shiftPick":
            guard let page = tab() else { answer(["error": "split shiftPick needs id"]); return }
            browser.extendTabSelection(to: page, modifiers: .shift)
            reply()
        case "pressReload":
            // Press the rendered button through accessibility. A hidden
            // window doesn't deliver pointer events to SwiftUI buttons.
            let help = request["stop"] as? Bool == true ? "Stop   ⌘." : browser.shortcuts.tip("Reload", "view.reload")
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            func press(_ element: AnyObject) -> Bool {
                if element is WKWebView { return false }
                if element.accessibilityHelp?() == help {
                    return element.isAccessibilityEnabled?() == true && element.accessibilityPerformPress?() == true
                }
                return (element.accessibilityChildren?() ?? []).contains { press($0 as AnyObject) }
            }
            guard let window = browser.window, press(window) else {
                answer(["error": "could not press \(help)"]); return
            }
            reply()
        case "pick":
            // ⌘-clicks in the column on exactly these tabs, from no selection.
            guard let ids = request["ids"] as? [String] else { answer(["error": "split pick needs ids"]); return }
            let picked = ids.compactMap { Bench.find(["id": $0], in: browser) }
            browser.clearTabSelection()
            for page in picked { browser.extendTabSelection(to: page, modifiers: .command) }
            // The first ⌘-click picks the page in front too, as in the column.
            if let front = browser.active, !picked.contains(where: { $0 === front }),
               browser.selectedTabIDs.contains(front.id) {
                browser.extendTabSelection(to: front, modifiers: .command)
            }
            reply()
        case "pairPicked":
            // The tab menu's Open 2 Tabs in Split View, right-clicked on id.
            browser.pairPickedTabs(focus: tab())
            reply()
        case "closePicked":
            // The tab menu's Close Tabs, right-clicked among the picked.
            browser.closePickedTabs()
            reply()
        case "fill":
            guard let blank = tab(), let page = tab("with") else { answer(["error": "split fill needs id and with"]); return }
            browser.fill(blank, with: page)
            reply()

        default:
            answer(["error": "unknown split action"])
        }
    }

    private func splitState(_ browser: Browser) -> [String: Any] {
        func short(_ id: UUID?) -> Any {
            guard let id, let tab = browser.tabs.first(where: { $0.id == id }) else { return NSNull() }
            return Bench.short(tab)
        }
        return [
            "tabs": browser.tabs.map { tab in
                [
                    "id": Bench.short(tab),
                    "title": tab.title,
                    // What its row says (Tab.label), and the name you gave it.
                    "label": tab.label,
                    "name": tab.name ?? "",
                    "url": tab.address?.absoluteString ?? "",
                    "blank": tab.isBlank,
                    // One of Search's own pages (InternalPages.swift), by its address.
                    "internal": tab.page?.url.absoluteString ?? "",
                    "canBack": tab.canGoBack,
                    "canForward": tab.canGoForward,
                    "built": tab.built != nil,
                    "shy": tab.shy,
                    "bench": tab.bench,
                    "asleep": tab.asleep,
                    // Its page in another window (Twins.takeLivePage), and
                    // whether the picture of it is up under the word.
                    "away": tab.away,
                    "covered": tab.cover != nil,
                    "pinned": tab.pin != nil,
                    "awakeReason": browser.awake(because: tab) ?? "",
                    "staysReason": browser.stays(because: tab) ?? "",
                    // How long it counts as left (Closing.swift), and when
                    // you last looked, for ⌃Tab: letting go moves only the first.
                    "idle": Date().timeIntervalSince(tab.leftSince),
                    "looked": Date().timeIntervalSince(tab.touched),
                    // Which web view holds its page, while it has one: the
                    // same after a pin or an unpin, as nothing was loaded again.
                    "web": tab.built.map { String(UInt(bitPattern: ObjectIdentifier($0).hashValue), radix: 16) } ?? "",
                    // Whether its page is in a window, and kept there unseen
                    // for a call (StageView.calls); whether it is on one; and
                    // whether the keys would go to it.
                    "inWindow": tab.built?.window != nil,
                    "heldForCall": tab.built.map { web in (web.superview as? StageView)?.holdsCall(web) == true } ?? false,
                    "onCall": tab.built.map { StageView.onCall($0) } ?? false,
                    // Whether a covered window hides the page from WebKit
                    // (Tab.settleAwake): off while on a call.
                    "occlusionDetection": tab.built.map { NativePiP.occlusionDetectionEnabled($0) } ?? false,
                    "hasKeys": tab.built.map { web in
                        (web.window?.firstResponder as? NSView).map { $0 === web || $0.isDescendant(of: web) } ?? false
                    } ?? false,
                ] as [String: Any]
            },
            "splits": browser.splits.map { pair in
                [
                    "id": pair.id.uuidString,
                    "left": short(pair.left),
                    "right": short(pair.right),
                    "fraction": pair.fraction,
                    "tabs": pair.tabs.map { short($0) },
                    "sizes": pair.sizes,
                    "axis": pair.axis.rawValue,
                    "lanes": pair.lanes,
                    "across": pair.across,
                    "focused": short(pair.focused),
                ] as [String: Any]
            },
            "activeID": short(browser.activeID),
            "displayedIDs": browser.displayedTabs.map { Bench.short($0) },
            "mediaAwake": browser.pageServices.display.mediaActivity.active,
            "visibleIDs": browser.tabs.filter { browser.visibleTabIDs.contains($0.id) }.map { Bench.short($0) },
            "shownIDs": browser.shownTabs.map { Bench.short($0) },
            "groups": browser.tabGroups.map { ["id": $0.id.uuidString, "collapsed": $0.collapsed] as [String: Any] },
            "groupIDs": browser.tabs.map { $0.groupID?.uuidString ?? "" },
            "enabled": browser.prefs.splitView,
            "finding": browser.finding,
            // Hide Elements pointing, and the last thing Search said.
            "veiling": browser.veiling,
            "announced": browser.announcement ?? "",
            "needle": browser.needle,
            "findStatus": browser.findStatus ?? "",
            "pins": browser.tabs.filter { $0.pin != nil }.map { Bench.short($0) },
            // Every pin kept as a row, drawn so or not (Tab.listed).
            "listed": browser.tabs.filter { $0.pin != nil && $0.listed }.map { Bench.short($0) },
            // The pins as the column draws them: squares, and rows under them
            // (a split pinned whole is rows, the rows on or off).
            "squares": browser.squarePins.map { Bench.short($0) },
            "pinRows": browser.listedPins.map { Bench.short($0) },
            // What ⇧⌘T would bring back, as its menu item says it.
            "reopenTitle": browser.reopenTitle,
            "ghosts": browser.ghosts.count,
            // The pins every space shows (the profile’s pin library), and which cookie
            // store each pin's tab signs in with.
            "everywhere": browser.tabs.filter { $0.pin != nil && $0.everywhere }.map { Bench.short($0) },
            "pinStores": Dictionary(uniqueKeysWithValues: browser.tabs.filter { $0.pin != nil }
                .map { (Bench.short($0), $0.store.identifier?.uuidString ?? "default") }),
            // What pages of the pair asked, oldest first (see PaneQuestion).
            "questions": browser.paneQuestions.map { question in
                ["tab": short(question.tab), "host": question.host, "message": question.message,
                 "kind": { switch question.kind { case .alert: "alert"; case .confirm: "confirm"; case .prompt: "prompt" } }()]
            },
            "held": browser.prompts.heldDialogs.mapValues(\.count).reduce(into: [String: Int]()) { out, entry in
                if let tab = browser.tabs.first(where: { $0.id == entry.key }) { out[Bench.short(tab)] = entry.value }
                // A peek hidden behind another tab waits too (see Browser.ask).
                if entry.key == browser.peekTab?.id { out["peek"] = entry.value }
            },
            "paneFrames": browser.tabs.compactMap { tab -> [String: Any]? in
                guard let web = tab.built, let window = browser.window, web.window === window else { return nil }
                let frame = web.convert(web.bounds, to: nil)
                return ["id": Bench.short(tab), "x": Double(frame.minX),
                        "y": Double(window.frame.height - frame.maxY),
                        "width": Double(frame.width), "height": Double(frame.height)]
            },
            "spaceID": browser.spaceID.uuidString,
            "spaceIDs": browser.spaces.map { $0.id.uuidString },
            // Tabs picked in the column (⌘- or ⇧-click), and what Open 2 Tabs
            // in Split View would pair: off while the menu's item is off.
            "selected": browser.tabs.filter { browser.selectedTabIDs.contains($0.id) }.map { Bench.short($0) },
            "pickedPair": browser.pickedPair.map { [Bench.short($0.left), Bench.short($0.right)] } ?? [],
            // What Open 2–4 Tabs in Split View would put together.
            "pickedSplit": browser.pickedSplit?.map { Bench.short($0) } ?? [],
            "canAddPane": browser.canAddPane,
            "most": TabSplit.most,
            "pickedPaired": browser.pickedTabsArePaired,
        ]
    }

    /// Extensions, from the shell. Installing asks as it always does, except
    /// in a test run given `yes` — a real browser can't be made to skip it.
    @available(macOS 15.4, *)
    private func extensionCommand(_ verb: String, _ request: [String: Any], browser: Browser, _ channel: AutomationReply) {
        let answer = channel.send
        let extensions = browser.extensionOwner
        let skip = Store.testing && (request["yes"] as? Bool ?? false)
        switch verb {
        case "extensions":
            answer(["started": extensions.started, "busy": extensions.busy.sorted(), "watching": extensions.watch.status(in: extensions.groupWatch), "extensions": extensions.installed.map { item -> [String: Any] in
                let context = extensions.contexts[item.id]
                let action = context.flatMap { $0.action(for: extensions.activeAdapter(for: $0)) }
                return [
                    "id": item.id, "name": item.name, "version": item.version, "enabled": item.enabled,
                    "loaded": context != nil, "private": context?.hasAccessToPrivateData ?? false,
                    "failure": extensions.notStarted[item.id] ?? "",
                    "cantDo": context.flatMap { Extensions.cantDo($0.webExtension.manifest) } ?? "",
                    "base": context?.baseURL.absoluteString ?? "",
                    "errors": (context.map(Extensions.errors(of:)) ?? []).map { e in
                        let under = Extensions.errors(in: [e.userInfo[NSUnderlyingErrorKey]].compactMap { $0 } as NSArray).first.map { " ← \($0.text) \($0.userInfo)" } ?? ""
                        return e.text + under + (e.userInfo.isEmpty ? "" : " \(e.userInfo.filter { $0.key != NSLocalizedDescriptionKey && $0.key != NSUnderlyingErrorKey })")
                    },
                    "reported": extensions.errors[item.id] ?? [],
                    "action": action?.label ?? "", "badge": action?.badgeText ?? "",
                    "popup": action?.presentsPopup ?? false,
                    "pinned": item.pinned ?? false, "source": item.source ?? "",
                    "held": item.heldUpdate ?? "",
                    // Its commands, with the key each has now (Settings › Shortcuts).
                    "commands": (context?.commands ?? []).map { command -> [String: Any] in
                        ["id": command.id, "key": KeyCombo(activation: command.activationKey, flags: command.modifierFlags)?.display ?? ""]
                    },
                ]
            }])
        case "ext-add":
            guard let text = request["id"] as? String else { answer(["error": "ext-add needs an id or link"]); return }
            extensions.install(from: text, confirm: !skip)
            answer(["started": true])
        case "ext-crx":
            // Test runs only: a store package on disk, verified against its id.
            guard Store.testing else { answer(["error": "ext-crx only works on a --test run"]); return }
            guard let path = request["path"] as? String, let id = request["id"] as? String,
                  let data = FileManager.default.contents(atPath: path)
            else { answer(["error": "ext-crx needs a path and an id"]); return }
            Task { await extensions.installForTests(crx: data, id: id) }
            answer(["started": true])
        case "ext-fetches":
            // Test runs only: what went through ExtensionFetch — addresses,
            // statuses, cookie names, never a value.
            guard Store.testing else { answer(["error": "ext-fetches only works on a --test run"]); return }
            answer(["trace": extensions.fetch.trace, "on": extensions.fetch.on])
            if request["clear"] as? Bool == true { extensions.fetch.clearTrace() }
        case "ext-safari":
            // Settings › Extensions › From Safari apps: what it would list.
            // In a test run, "in" names other folders to look through.
            let places = Store.testing ? (request["in"] as? [String])?.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
            // "add": a folder, added the way its Add button does — the
            // button's own check decides, even for one no longer listed.
            if let add = request["add"] as? String {
                let folder = URL(fileURLWithPath: add, isDirectory: true)
                let item = SafariApps.scan(in: places ?? SafariApps.places).first { $0.folder.path == add }
                    ?? SafariApps.Found(app: "?", appPath: "", name: "?", folder: folder, id: Crx.unpackedID(for: folder))
                var destination: UUID?
                if Store.testing, let name = request["destination"] as? String {
                    guard let profile = browser.directory.profiles.list.first(where: { $0.name == name }) else {
                        answer(["error": "no such profile"]); return
                    }
                    destination = profile.id
                }
                guard let target = browser.pageServices.extensions.importTarget(destination, from: browser.profileID) else {
                    answer(["error": "no such profile"]); return
                }
                SafariApps.add(item, to: target, confirm: !skip)
                answer(["adding": item.id])
                return
            }
            answer(["on": browser.defaults.bool(forKey: SafariApps.key), "found": SafariApps.scan(in: places ?? SafariApps.places).map {
                ["app": $0.app, "name": $0.name, "folder": $0.folder.path, "id": $0.id]
            }])
        case "ext-folder":
            guard let path = request["path"] as? String else { answer(["error": "ext-folder needs a path"]); return }
            extensions.installFolder(at: URL(fileURLWithPath: path), confirm: !skip)
            answer(["started": true])
        case "ext-press":
            guard let id = request["id"] as? String else { answer(["error": "ext-press needs an id"]); return }
            extensions.press(id)
            answer(["pressed": true])
        case "ext-enable":
            guard let id = request["id"] as? String else { answer(["error": "ext-enable needs an id"]); return }
            extensions.setEnabled(id, request["on"] as? Bool ?? true)
            answer(["enabled": request["on"] as? Bool ?? true])
        case "ext-private":
            guard Store.testing else { answer(["error": "only in a test run"]); return }
            guard let id = request["id"] as? String, let context = extensions.contexts[id] else {
                answer(["error": "ext-private needs a loaded extension's id"]); return
            }
            extensions.setPrivate(id, request["on"] as? Bool ?? true)
            answer(["private": context.hasAccessToPrivateData])
        case "ext-sites":
            // Where an extension runs (Settings › Extensions › Runs on): set
            // with "mode" (all, some, click) and "hosts", or "here": true for
            // the right-click's Run on This Site; read without them.
            guard Store.testing else { answer(["error": "only in a test run"]); return }
            guard let id = request["id"] as? String, let context = extensions.contexts[id] else {
                answer(["error": "ext-sites needs a loaded extension's id"]); return
            }
            if let mode = (request["mode"] as? String).flatMap(SiteAccess.Mode.init(rawValue:)) {
                let hosts = (request["hosts"] as? [String])?.compactMap(SiteAccess.host(from:)) ?? extensions.siteAccess(id).hosts
                extensions.setSiteAccess(id, SiteAccess(mode: mode, hosts: hosts))
            }
            if request["here"] as? Bool == true { extensions.runHere(id) }
            let access = extensions.siteAccess(id)
            let reaches = (request["url"] as? String).flatMap(URL.init(string:)).map { context.hasAccess(to: $0) }
            answer(["mode": access.mode.rawValue, "hosts": access.hosts, "runsHere": extensions.runsHere(id),
                    "reaches": reaches.map { $0 as Any } ?? NSNull(),
                    "denied": context.deniedPermissionMatchPatterns.keys.map(\.string).sorted(),
                    "granted": context.grantedPermissionMatchPatterns.keys.map(\.string).sorted(),
                    "clicked": (extensions.clickGrants[id] ?? [:]).values.map(\.host).sorted()])
        case "capture":
            // Extensions' screen recording: ids given, what is recording, who
            // may, and the last request with its answer.
            answer(extensions.capture.state(in: extensions))
        case "capture-stop":
            guard let id = request["id"] as? String else { answer(["error": "capture-stop needs an id"]); return }
            extensions.capture.stop(id)
            answer(["stopping": id])
        case "ext-answer":
            // In a test run: answer every extension's question yes or no
            // without asking, or go back to asking.
            guard Store.testing else { answer(["error": "only in a test run"]); return }
            switch request["answer"] as? String {
            case "yes": extensions.answerForTests = true
            case "no": extensions.answerForTests = false
            default: extensions.answerForTests = nil
            }
            answer(["answer": request["answer"] as? String ?? "ask", "asked": extensions.asked])
        case "ext-check":
            // Test runs only: the store update check, now if it is due. `age`
            // moves the last check and the planned retry that many seconds
            // into the past, as if time had gone by; `base` asks somewhere
            // else (an address that refuses, for a failed check). Answers
            // once the round is over, with what is planned next.
            guard Store.testing else { answer(["error": "ext-check only works on a --test run"]); return }
            let settings = extensions.defaults
            if let base = request["base"] as? String { extensions.updateEndpoint = base }
            if let age = request["age"] as? Double {
                for key in [Extensions.checkedKey, Extensions.retryKey] {
                    if let date = settings.object(forKey: key) as? Date { settings.set(date.addingTimeInterval(-age), forKey: key) }
                }
            }
            let before = extensions.updateRound
            extensions.checkForUpdates()
            let round = extensions.updateRound
            Task { @MainActor in
                await round?.value
                func date(_ key: String) -> Any { (settings.object(forKey: key) as? Date).map { $0.timeIntervalSinceNow } ?? NSNull() }
                answer([
                    "ran": round != nil && round != before,
                    "checkedAgo": (settings.object(forKey: Extensions.checkedKey) as? Date).map { -$0.timeIntervalSinceNow } ?? NSNull(),
                    "retryIn": date(Extensions.retryKey),
                    "failures": settings.integer(forKey: Extensions.failuresKey),
                    "versions": Dictionary(uniqueKeysWithValues: extensions.installed.map { ($0.id, $0.version) }),
                ])
            }
        case "ext-shot":
            // A picture of the extension's popup, while it is open.
            guard let id = request["id"] as? String, browser.pageServices.extensions.popup.extensionID == id,
                  let web = browser.pageServices.extensions.popup.view, let path = request["path"] as? String
            else { answer(["error": "no popup open for that extension"]); return }
            shoot(web, to: URL(fileURLWithPath: path), width: nil, channel)
        case "ext-menu":
            // The list behind the puzzle button, as a picture.
            guard let path = request["path"] as? String, let data = extensionMenuPicture(for: browser.extensionOwner)?.representation(using: .png, properties: [:]) else {
                answer(["error": "ext-menu needs a path"])
                return
            }
            do { try data.write(to: URL(fileURLWithPath: path)); answer(["saved": path]) }
            catch { answer(["error": error.localizedDescription]) }
        case "ext-pin":
            guard let id = request["id"] as? String else { answer(["error": "ext-pin needs an id"]); return }
            extensions.setPinned(id, request["on"] as? Bool ?? true)
            answer(["pinned": request["on"] as? Bool ?? true])
        case "ext-reload":
            guard let id = request["id"] as? String else { answer(["error": "ext-reload needs an id"]); return }
            extensions.reload(id)
            answer(["reloading": true])
        case "ext-remove":
            guard let id = request["id"] as? String else { answer(["error": "ext-remove needs an id"]); return }
            extensions.remove(id)
            answer(["removed": true])
        case "ext-popup":
            // JavaScript in the extension's popup, while it is open.
            guard let id = request["id"] as? String, browser.pageServices.extensions.popup.extensionID == id,
                  let web = browser.pageServices.extensions.popup.view
            else { answer(["error": "no popup open for that extension"]); return }
            web.evaluateJavaScript(request["js"] as? String ?? "document.title") { value, error in
                if let error { answer(["error": error.localizedDescription]); return }
                // Whether the popover is up, and where its window stands
                // beside the browser's, from their bottom-left corners.
                let frame = { (w: NSWindow?) in w.map { [Int($0.frame.minX), Int($0.frame.minY), Int($0.frame.width), Int($0.frame.height)] } ?? [] }
                answer(["value": Bench.plain(value), "up": browser.pageServices.extensions.popup.isUp,
                        "visible": web.window?.isVisible ?? false, "frame": frame(web.window), "browser": frame(browser.window),
                        "placement": browser.pageServices.extensions.popup.placement, "popover": browser.pageServices.extensions.popup.drawn])
            }
        case "ext-page":
            // One of the extension's own pages in a bench tab, where `eval`
            // runs with the extension's APIs.
            guard let id = request["id"] as? String, let context = extensions.contexts[id] else {
                answer(["error": "no such extension loaded"])
                return
            }
            let path = (request["path"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let tab = browser.benchOpen(context.baseURL.appendingPathComponent(path))
            house(tab)
            answer(describe(tab))
        default:
            answer(["error": "unknown"])
        }
    }

    /// The tab a request names, among the ones the bench opened itself. The
    /// bench is how this browser is driven while somebody is using it, and
    /// reading, clicking or sleeping in one of their tabs is not part of
    /// that: a script here is meant for tabs marked with the flask. A
    /// SEARCH_PROBE run has nobody's tabs in it, so there any tab answers,
    /// as for `tap` and `select`: a popup a bench page opened with
    /// `window.open` carries no flask and would be out of reach otherwise.
    static func find(_ request: [String: Any], in browser: Browser) -> Tab? {
        guard let ref = (request["id"] as? String)?.lowercased(), !ref.isEmpty else { return nil }
        // A coding agent's tab is the agent's, and yours: never a script's.
        return browser.tabs.first { (Store.testing || $0.bench) && !$0.agent && $0.id.uuidString.lowercased().hasPrefix(ref) }
    }

    /// The tab a request names, or with "little": true the newest small
    /// window's, which is in no row.
    static func page(_ request: [String: Any], in browser: Browser) -> Tab? {
        request["little"] as? Bool == true ? browser.windows.littleWindows.all.last?.tab : Bench.find(request, in: browser)
    }

    static func missing(_ request: [String: Any]) -> [String: Any] {
        ["error": "no tab “\(request["id"] as? String ?? "")” — see tabs"]
    }

    private func describe(_ tab: Tab) -> [String: Any] {
        [
            "id": Bench.short(tab),
            "url": tab.address?.absoluteString ?? "",
            "page": tab.pageAddress?.absoluteString ?? "",
            "internal": tab.page?.url.absoluteString ?? "",
            "title": tab.title,
            "name": tab.name ?? "",
            // The group it is in, by name, whether or not groups are on.
            "group": browser?.group(of: tab).flatMap { id in browser?.tabGroups.first { $0.id == id }?.name } ?? "",
            "loading": tab.loading,
            // The failure up over the page instead of it, "" for none.
            "failure": tab.failure ?? "",
            // Tries made at a page that couldn't be found, and whether
            // another is still to come (DNSRetry).
            "dnsTries": tab.dnsRetry.done,
            "dnsPending": tab.dnsRetry.pending,
            "hollow": tab.hollow,
            "view": tab.built?.url?.absoluteString ?? "",
            "bench": tab.bench,
            "active": tab.id == browser?.activeID,
            // Where the page is, as its tab would say it at rest, and whether
            // it says it now: the setting on, the tab you're on, not edited
            // (see AtRest.swift).
            "atRest": tab.services.labels.of(tab.restAddress)?.text ?? "",
            "atRestShown": browser.map { tab.id == $0.activeID && $0.editingTab != tab.id && tab.addressLabel(always: $0.prefs.showsAddress) != nil } ?? false,
            "asleep": tab.asleep,
            "shy": tab.shy,
            "noisy": tab.noisy,
            "stilled": tab.stilled,
            "muted": tab.muted,
            // The camera and the microphone the page has: "none", "active"
            // or "muted" (CaptureSign.swift).
            "camera": Bench.said(tab.capture.camera),
            "microphone": Bench.said(tab.capture.microphone),
            // Darkened by Search, as the page last said, and what the page
            // was seen to be: dark by itself, light, or not looked at (see
            // Dusk.swift).
            "dusked": tab.dusked,
            "duskNative": tab.duskNative.map { $0 ? "dark" : "light" } ?? "",
            "extensions": { if #available(macOS 15.4, *) { return tab.carriesExtensions } else { return false } }(),
            // The page's WebKit process, for measuring what it holds.
            "process": tab.built.flatMap { $0.value(forKey: "_webProcessIdentifier") as? Int } ?? 0,
            // The icon it wears, as one averaged colour: enough to tell a
            // test's plain squares apart. "" for none.
            "icon": tab.icon.map(Bench.colour) ?? "",
        ]
    }

    private static func colour(_ image: NSImage) -> String {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return "" }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 1, height: 1))
        NSGraphicsContext.restoreGraphicsState()
        guard let c = rep.colorAt(x: 0, y: 0) else { return "" }
        return String(format: "%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    /// What is left of TEXT laid out WIDTH wide, cut at the end or in the
    /// middle with a "…" as a one-line Text is: all of it if it fits, else
    /// as many letters as fit beside the "…", else the "…" alone, else
    /// nothing. Close to SwiftUI's own, which says nothing of what it cut.
    static func cut(_ text: String, to width: CGFloat, size: CGFloat, medium: Bool, middle: Bool) -> String {
        let font = NSFont.systemFont(ofSize: size, weight: medium ? .medium : .regular)
        let fits = { (line: String) in (line as NSString).size(withAttributes: [.font: font]).width <= width + 0.5 }
        if fits(text) { return text }
        let letters = Array(text)
        for kept in stride(from: letters.count - 1, through: 1, by: -1) {
            let head = middle ? (kept + 1) / 2 : kept
            let line = String(letters[..<head]) + "…" + String(letters[(letters.count - (kept - head))...])
            if fits(line) { return line }
        }
        return fits("…") ? "…" : ""
    }

    static func short(_ tab: Tab) -> String {
        String(tab.id.uuidString.prefix(8)).lowercased()
    }

    /// The address field, wherever it is in the window.
    static func addressField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.delegate is AddressField.Coordinator { return field }
        for sub in view.subviews { if let found = addressField(in: sub) { return found } }
        return nil
    }

    /// Milliseconds from `start` to the run loop's next rest — after every
    /// observer that runs before it sleeps, Core Animation's commit included.
    static func whenResting(since start: CFTimeInterval) -> Future<Double, Never> {
        Future { resolve in
            let once = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue,
                                                          false, CFIndex.max) { _, _ in
                resolve(.success((CACurrentMediaTime() - start) * 1000))
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), once, .commonModes)
        }
    }

    /// Once the page has stopped loading, or the time is up.
    private func wait(for tab: Tab, until limit: Date, _ channel: AutomationReply) {
        guard channel.pending else { return }
        let answer = channel.send
        if !tab.loading, tab.address != nil {
            // A beat for the document's own scripts to settle.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                var out = describe(tab)
                if let failure = tab.failure { out["failure"] = failure }
                answer(out)
            }
            return
        }
        guard Date() < limit else {
            var out = describe(tab)
            out["timeout"] = true
            answer(out)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.wait(for: tab, until: limit, channel)
        }
    }

    // MARK: - the room off screen

    /// Shared with coding agents (PageRoom, in PageHands.swift).
    private var room: NSWindow? { pageRoom.window }

    /// A capture state as the bench says it.
    static func said(_ state: WKMediaCaptureState) -> String {
        switch state {
        case .active: return "active"
        case .muted: return "muted"
        default: return "none"
        }
    }

    static func onScreen(_ window: NSWindow) -> Bool {
        NSScreen.screens.contains { $0.frame.intersects(window.frame) }
    }

    private let frameProbe = BenchFrames()

    /// A page nobody is looking at has to be somewhere to be laid out at all.
    /// The stage takes it back the moment you pick its tab, and it comes
    /// here again when the bench next needs it.
    private func house(_ tab: Tab) {
        pageRoom.house(tab)
    }

    /// The last page `ai read` read, for `ai check`.
    private var aiRead: AIPage.Read?

    private func makeRoom() -> NSWindow {
        pageRoom.made()
    }

    private func shoot(_ tab: Tab, to file: URL, width: Double?, _ channel: AutomationReply) {
        shoot(tab.web, to: file, width: width, channel)
    }

    private func shoot(_ web: WKWebView, to file: URL, width: Double?, _ channel: AutomationReply) {
        channel.keep(PageHands.snapshot(web, width: width)
            .sink { completion in
                if case .failure(let error) = completion { channel.send(["error": error.localizedDescription]) }
            } receiveValue: { rep in
                guard let png = rep.representation(using: .png, properties: [:]) else {
                    channel.send(["error": "no picture"])
                    return
                }
                do {
                    try png.write(to: file)
                    channel.send(["path": file.path, "width": rep.pixelsWide, "height": rep.pixelsHigh])
                } catch {
                    channel.send(["error": error.localizedDescription])
                }
            })
    }

    // MARK: - page-side helpers

    /// A JavaScript value the way JSON can carry it.
    static func plain(_ value: Any?) -> Any {
        guard let value else { return NSNull() }
        if JSONSerialization.isValidJSONObject(["v": value]) { return value }
        return String(describing: value)
    }

    /// Where an element's middle is, in the page's own points, scrolled
    /// into view first. A selector, or `text=…` for a button or link by its
    /// words.
    private static func locate(_ selector: String) -> String {
        let sel = (try? JSONSerialization.data(withJSONObject: [selector])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        return """
        (function () {
          var s = \(sel), el = null;
          if (s.indexOf('text=') === 0) {
            var want = s.slice(5).trim().toLowerCase();
            el = Array.prototype.find.call(document.querySelectorAll('button, a, [role=button], input[type=submit]'), function (e) {
              return ((e.innerText || e.value || '').trim().toLowerCase()) === want;
            }) || null;
          } else {
            el = document.querySelector(s);
          }
          if (!el) return null;
          el.scrollIntoView({ block: 'center', inline: 'nearest' });
          var r = el.getBoundingClientRect();
          return [r.left + r.width / 2, r.top + r.height / 2];
        })()
        """
    }

    /// Click, type into, or submit the element a selector names. Typing goes
    /// through the field's own setter and fires the events a keystroke
    /// would, the same as the password filler, so frameworks notice.
    private static func act(_ verb: String, selector: String, text: String) -> String {
        let sel = (try? JSONSerialization.data(withJSONObject: [selector])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        let txt = (try? JSONSerialization.data(withJSONObject: [text])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        return """
        (function () {
          var el = document.querySelector(\(sel));
          if (!el) return 'nothing matches ' + \(sel);
          if (el.scrollIntoView) el.scrollIntoView({ block: 'center', inline: 'nearest' });
          var verb = '\(verb)';
          if (verb === 'click') { el.focus && el.focus(); el.click(); return 'ok'; }
          if (verb === 'submit') {
            var form = el.tagName === 'FORM' ? el : el.form || el.closest('form');
            if (!form) return 'no form around ' + \(sel);
            if (form.requestSubmit) form.requestSubmit(); else form.submit();
            return 'ok';
          }
          el.focus && el.focus();
          var value = \(txt);
          if (el.isContentEditable) {
            el.textContent = value;
            el.dispatchEvent(new InputEvent('input', { bubbles: true, data: value, inputType: 'insertText' }));
            return 'ok';
          }
          var proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
          var setter = Object.getOwnPropertyDescriptor(proto, 'value');
          if (setter && setter.set) setter.set.call(el, value); else el.value = value;
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return 'ok';
        })();
        """
    }
}

extension Bench {
    /// How far the column's rows are scrolled, if they scroll.
    @MainActor static func columnOffset(_ browser: Browser) -> Double? {
        guard let window = browser.window, let frame = window.contentView?.superview, browser.prefs.sidebar else { return nil }
        let width = Double(browser.prefs.columnWidth), whole = Double(window.frame.width)
        let onRight = browser.prefs.sidePosition == .right
        func scrolls(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
        }
        let column = scrolls(in: frame).first { view in
            let rect = view.convert(view.bounds, to: nil)
            return rect.height > 60 && Double(rect.width) <= width + 1
                && (onRight ? Double(rect.minX) >= whole - width - 1 : Double(rect.maxX) <= width + 1)
        }
        return column.map { Double($0.contentView.bounds.minY) }
    }

    /// Each pass of the main run loop for `seconds`, from waking to going
    /// back to sleep: when it started after `start`, how long it took and
    /// the rows built in it ("spacetime", "swipetime"). The passes are
    /// observed immediately and delivered once the caller is ready and
    /// the sampling period is over.
    @MainActor static func timePasses(draws: ViewDraws, for seconds: Double, from start: CFAbsoluteTime,
                                      watching browser: Browser? = nil) -> AnyPublisher<[[String: Any]], Never> {
        var passes: [[String: Any]] = []
        var woke: CFAbsoluteTime = 0
        var rows = 0
        draws.bodies = [:]
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { _, _ in
            woke = CFAbsoluteTimeGetCurrent()
        }
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
            let now = CFAbsoluteTimeGetCurrent()
            let began = woke > 0 ? woke : start
            let built = draws.bodies["row", default: 0]
            var pass: [String: Any] = ["at": ((began - start) * 1000).rounded(), "ms": ((now - began) * 10000).rounded() / 10,
                                       "rows": built - rows]
            // Where the column's scroll stands as the pass ends: a jump shows.
            if let browser, let offset = Bench.columnOffset(browser) { pass["offset"] = offset }
            // Whether the column's own rows are the ones on show, not the map's.
            if let browser { pass["shown"] = browser.spaceSwipe == 0 }
            // The space the column has taken by the end of the pass.
            if let browser { pass["space"] = browser.space.name }
            passes.append(pass)
            rows = built
            woke = 0
        }
        let observers = [wake, sleep].compactMap { $0 }
        for observer in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        let ends = Date().addingTimeInterval(seconds)
        return Deferred {
            Future { resolve in
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, ends.timeIntervalSinceNow)) {
                    for observer in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
                    resolve(.success(passes))
                }
            }
        }.eraseToAnyPublisher()
    }
}

/// Each pass of the main run loop, from waking to going back to sleep, in
/// milliseconds: the ones that carried a pointer move ("hoversweep") apart
/// from the rest (timers, animation, anything else).
@MainActor
final class LoopClock {
    private(set) var marked: [Double] = []
    private(set) var unmarked: [Double] = []
    private var woke: CFAbsoluteTime = 0
    private var carrying = false
    private var observers: [CFRunLoopObserver] = []

    isolated deinit { stop() }

    func mark() { carrying = true }

    func start() {
        // First to hear the loop wake, last to hear it sleep: after Core
        // Animation's commit, which is where SwiftUI's update lands.
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { [weak self] _, _ in
            self?.woke = CFAbsoluteTimeGetCurrent()
        }
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { [weak self] _, _ in
            guard let self, woke > 0 else { return }
            let ms = (CFAbsoluteTimeGetCurrent() - woke) * 1000
            if carrying { marked.append(ms) } else { unmarked.append(ms) }
            carrying = false
            woke = 0
        }
        for observer in [wake, sleep].compactMap({ $0 }) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
    }

    func stop() {
        for observer in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observers = []
    }

    static func summary(_ values: [Double]) -> [String: Double] {
        guard !values.isEmpty else { return ["count": 0] }
        let sorted = values.sorted()
        func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int(q * Double(sorted.count)))] }
        return ["count": Double(sorted.count), "p50": at(0.5), "p95": at(0.95), "max": sorted.last!,
                "total": sorted.reduce(0, +)]
    }
}


/// Apple's helper, stood in for in a test run (bench `appleoffer`): it starts,
/// counts that it did, and never answers, so a pairing begun from the offer
/// waits for a code that never comes. Apple's own is never run from a test.
final class StandInLink: AppleLink {
    final class Offers {
        var asks = false
        var available = true
    }
    let offers: Offers

    private let socket: URL?

    init(offers: Offers = Offers(), socket: URL? = nil) {
        self.socket = socket
        self.offers = offers
    }

    let events = AppleLinkEvents()
    private(set) var starts = 0
    func start() throws { starts += 1 }
    func send(_ message: [String: Any]) throws {}
    func stop() {}
}

extension StandInLink: ApplePasswordHelper {
    var canOffer: Bool { offers.asks && offers.available }

    func makeLink(kept: Bool) throws -> AppleLink {
        guard canOffer else {
            throw ApplePasswords.Unavailable(errorDescription: "Apple's Passwords helper isn't run in a test")
        }
        return self
    }

    func silence() -> String {
        guard #available(macOS 15.4, *), Store.testing, Store.world != nil, let socket else { return "no keeper runs" }
        return UnixSocket.silence(socket)
    }
}

/// A simulated installation shares its switches but never a pairing
/// operation, connection, or real helper between windows.
@MainActor
final class ProbeAppleConnections {
    private let offers = StandInLink.Offers()

    func forWindow() -> ApplePasswords { ApplePasswords(helper: StandInLink(offers: offers)) }
}
