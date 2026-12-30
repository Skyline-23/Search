import SwiftUI
import WebKit
import Combine
import EventDelivery
import TabPolicy

/// The observable state for one window. Actions live beside the feature that owns them.
@MainActor
final class Browser: NSObject, ObservableObject {
    /// Where the run of tabs across the top is in the window, from its top
    /// left corner, and whether it holds more than it shows: a mouse's
    /// wheel over it turns it sideways then (WheelSteps.sideways, idea 1702).
    var topRun = TabStripGeometry()
    /// With groups on, every change to the row ends with it put back in the
    /// order it is shown in (see arrangeGroupedTabs): a tab made by a link,
    /// Peek, the little window or Move to Space lands wherever its own code
    /// puts it, and is then taken to its group or out of the groups' way.
    /// ⌘1–9, ⌃Tab and the extensions' tab indexes read this row, so it and
    /// what is on screen never disagree.
    @Published var tabs: [Tab] = [] {
        didSet {
            // What was worked out from the row goes with it (see grouped, active).
            indexedRow = nil
            activeHit = nil
            cachedDirectory = nil
            arrangeGroupedTabs()
            if !selectedTabIDs.isEmpty {
                let valid = selectedTabIDs.intersection(Set(tabs.map(\.id)))
                if valid != selectedTabIDs { selectedTabIDs = valid }
            }
            if let selectionAnchor, !tabs.contains(where: { $0.id == selectionAnchor }) {
                self.selectionAnchor = nil
            }
        }
    }
    /// Tabs picked with Command or Shift. The active page remains where it is.
    @Published var selectedTabIDs: Set<Tab.ID> = []
    var selectionAnchor: Tab.ID?
    let panePresentation = PanePresentation()
    @Published var splits: [TabSplit] = [] {
        // A pair taken apart can leave a peek's tab off screen.
        didSet {
            indexedRow?.forgetSplits()
            if peekTab != nil { followPeek() }
        }
    }
    /// Named tab sections in the current space, in display order.
    @Published var tabGroups: [TabGroup] = [] {
        didSet { indexedRow = nil }
    }
    @Published var editingGroupID: UUID?
    /// The tab on screen before the last change, and when it changed: a tab
    /// in the column opens as the button goes down (#625), so a tab carried
    /// from there onto the page finds its own page under the hand, and
    /// TabDrag puts this one back to split with.
    private(set) var cameFrom: (id: Tab.ID?, at: TimeInterval)?

    /// Picks that moved the rows themselves: a folded group shows the tab
    /// in front alone, so going from it takes its row away, and going to
    /// another opens the group. The column and the strip glide for those;
    /// any other pick moves only the live ground (SideBar, TabBar).
    var foldedPicks = 0

    @Published var activeID: Tab.ID? {
        didSet {
            guard oldValue != activeID else { return }
            columnMotion.resetEdge()
            if let id = activeID, let held = prompts.heldDialogs.removeValue(forKey: id) {
                DispatchQueue.main.async { held.forEach { $0.present() } }
            }
            cameFrom = (oldValue, ProcessInfo.processInfo.systemUptime)
            focusChanged(from: oldValue)
        }
    }

    let tabSwitcher = TabSwitcher()

    var tabJumps = TabJumps()

    /// The tab whose page is currently out in the little window. Nothing
    /// floating means no window: the two are checked against each other rather
    /// than trusted to stay in step.
    @Published var floating: Tab.ID? {
        didSet {
            if floating != oldValue { playback.floatingFrame = nil }
            guard floating == nil, floater.showing else { return }
            floater.drop()
        }
    }

    /// The tabs making sound, or paused from the player at the foot of the
    /// sidebar, the newest to start last (see Player.swift). Kept with the
    /// player off too, so that turning it on shows what already plays, but
    /// only redrawing the window while it is on: a tab starting or stopping
    /// a sound is otherwise nothing the window shows beyond its own row.
    var sounding: [Tab.ID] = [] {
        willSet { playersWillChange() }
    }

    let playback = PlaybackSession()
    lazy var tabEvents = TabEvents(self)

    /// Everything there is to set. Held here so the whole window redraws when
    /// one of them changes.
    let prefs: Preferences
    let windows: Browsers
    let draws: ViewDraws
    let tabText: TabTextMetrics
    let barProbe: BookmarkBarProbe?
    let columnProbe: ColumnProbe?
    let defaults: UserDefaults
    let profileStores: ProfileDependencies
    let pageServices: PageServices
    let webPermissions: WebPermissions
    let pageCaptures: PageCaptures
    let screenshots: Screenshots
    let linkSharing: any LinkSharing
    let routes: any ApplicationRoutes
    let shortcuts: ShortcutStore
    let contactOffers: any ContactOffering
    let menuProbe: MenuProbe?
    let meetingClock: MeetingClock
    let popovers: WindowPopovers
    let fileTransfers: TransferServices
    let automation: AutomationServices
    let otherDevices: any DeviceSuggestions
    let linkStatus = LinkStatus()

    /// The first-launch walk-through, over everything. Also from the menu.
    @Published var welcoming = false
    /// What's new, once after an update (see WhatsNew.swift).
    @Published var newsShowing = false
    /// Help › Search for iPhone… (see IPhoneAsk.swift).
    @Published var iphoneAsking = false

    // MARK: - bookmarks

    /// This window's profile's (see Profiles.swift).
    let bookmarks: Bookmarks

    /// The dropdown off the button.
    @Published var bookmarksOpen = false
    /// What hangs off the button instead of the list: the card for one
    /// bookmark, its name and folder, as ⇧⌘B opens it.
    @Published var bookmarkCard: Bookmark.ID?

    /// A site chip or its inline editor currently holds focus: Escape goes
    /// to it first before closing a blank tab or dismissing the floating field.
    var tilesHaveFocus = false

    @Published var fileImport: FileImportJob?
    var fileImportControl: ImportFile.Control?

    /// The sheet opened from Settings › Extensions: only the extensions
    /// ticked, on a browser that has some. Read once as it opens.
    var bringingExtensions = false

    /// ⌘S: the column folded away, and slid out over the page for a look
    /// while it is (see Fold.swift). Written down with the window, so it is
    /// still folded at the next launch (idea 738).
    @Published var folded = false {
        didSet {
            if !folded { columnMotion.held = false }
            if folded != oldValue, !isPopup { windows.saveSoon() }
        }
    }
    /// The window's pins left out of its column and its strip: a window of
    /// open tabs alone, as one a tab was dragged out to is in Arc (see
    /// Pinless.swift). Written down with the window, as the fold is.
    @Published var pinless = false {
        didSet {
            guard pinless != oldValue, !isPopup else { return }
            windows.saveSoon()
            leaveHiddenPin()
        }
    }
    @Published var peeking = false {
        // Going back in, the column still lies over the page while it
        // slides, and the page under it hears nothing until it has gone
        // (see covers).
        didSet {
            guard !peeking else { return }
            columnMotion.held = false
            if oldValue { columnMotion.goneAt = ProcessInfo.processInfo.systemUptime + self.prefs.motion.columnAway }
        }
    }
    var columnMotion = ColumnMotion()
    /// ⌘S on its way to folding the column: the page already has the room,
    /// the column has not moved yet (see Browser.toggleFold).
    @Published var foldingAway = false
    /// ⌘S folding the column away on glass: the column keeps the glass it
    /// sat on until it has gone (see Browser.columnGlass, idea 1317).
    @Published var leavingOnGlass = false
    /// ⌘S taking the column to icons only or back (Preferences.shrinks):
    /// its width glides, and the other spaces' rows kept out of sight for a
    /// swipe (SideBar.others) are left out meanwhile (idea 927).
    @Published var columnTurning = false
    /// The column kept in its place while it fades out or in (see
    /// Browser.moveColumn and Motion.fadesColumn).
    @Published var fadeHeld = false

    /// The address field, raised over a page by ⌘L. A blank tab shows it
    /// without being asked — there is nothing else for that tab to show.
    @Published var editing = false {
        // The field put away takes its chip with it.
        didSet {
            if !editing { typing.query.cancel() }
            if !editing, siteChip != nil { siteChip = nil }
            if !editing, launching { launching = false }
            // The field put away is no longer the address line's: left set,
            // the next ⌘T or ⌘K came up in the line instead of over the
            // page, and with the line turned off, nowhere at all (#1374).
            if !editing, inlineEdit { inlineEdit = false }
            if !editing { editingPeek = false }
        }
    }
    /// The field was raised by ⌘L over a peek: it shows the peek's address,
    /// or the words brought from ⌘K, and Return takes the peek there, not
    /// the tab underneath (idea 691).
    var editingPeek = false
    /// True while the field is up over a page for a tab that doesn't exist
    /// yet (Settings › General › New tab in a floating field): Return opens
    /// what was typed in a new tab, and putting the field away leaves the
    /// page you were on as it was.
    @Published var launching = false {
        didSet { if !launching { launchGroup = nil } }
    }
    /// The group the floating field was raised for, by New Tab in Group
    /// (newTab(inGroup:)): the tab Return makes goes to its end. Gone with
    /// the field.
    var launchGroup: UUID?

    var linkRun: LinkRun?
    /// The run as it was when a page's script opened a tab in front, for the
    /// ⌘-click that tab turns out to be (see openClicked).
    var runBeforeScript: (tab: Tab.ID, run: LinkRun)?

    /// The site Tab put in the field: what is typed next searches it.
    @Published var siteChip: SearchSite? {
        didSet {
            guard siteChip != oldValue else { return }
            // What one place suggested, or was searched for, is no answer
            // for another.
            typing.suggester.stop()
            typing.engineWords = ("", [])
            typing.pastSearches = nil
            guess()
        }
    }

    let typing: FieldState

    /// Bumped when what was typed isn't an address and can't be searched for.
    @Published var refusals = 0
    /// Bumped whenever the cursor should go back into the field.
    @Published var focusRequest = 0 {
        didSet { typing.focusAsked = CACurrentMediaTime() }
    }

    /// True while the field is a switcher rather than an address bar. ⌘K asks
    /// one question — which of the pages I already have open — and answering it
    /// with somewhere you went last week would be answering a different one.
    @Published var summoning = false
    /// True between the first ⌘K and letting go of ⌘.
    var cycling = false

    /// See active. Let go of whenever the row changes.
    var activeHit: Tab?
    var cachedDirectory: TabDirectory?

    /// The editing was started in the address line (AddressLine.swift), not
    /// by ⌘L: the field is that line's, and its suggestions hang under it.
    @Published var inlineEdit = false

    // MARK: - looking for something on the page

    @Published var finding = false
    /// The AI panel's conversation about the page, while it is open.
    @Published var assisting: Assistant?
    /// The side panel, beside the page (see SidePanel.swift): up or
    /// not, and what is in it.
    @Published var sidePanelShown = false
    @Published var sidePanel: SidePanelContent?
    var tabSettings = TabSettings()

    let findSession: FindSession

    /// ⌘F on the Settings tab: its Find a setting field takes the keys.
    @Published var settingsFind = 0

    // MARK: - taking things off pages

    let curtain: Curtain

    let floater: Float
    /// True while the pointer is picking things to hide.
    @Published var veiling = false
    /// The tab doing the picking, which is not always the one in front.
    weak var picking: Tab?
    /// True while Capture…'s layer is over a page (see Snap.swift).
    @Published var snapping = false
    private(set) var activeCapture: CaptureSession?
    var capture: CaptureSession {
        if let activeCapture { return activeCapture }
        let session = pageCaptures.makeSession()
        activeCapture = session
        return session
    }
    /// True while the list of what is hidden here is up.
    @Published var reviewing = false {
        didSet { if !reviewing { stopPeeking() } }
    }

    /// Where the list was dragged to in this window, kept while it is open;
    /// nil, a top corner (see HiddenPanelPlace).
    var hiddenPanelSpot: HiddenPanelPlace.Spot?

    /// The site whose style is being written, while View › Edit Site Style…
    /// is up (see SiteStyles.swift).
    @Published var styling: String?

    // MARK: - passwords

    /// A name and password a page has just sent, waiting to be offered a place
    /// in the keychain. Held only until you answer.
    @Published var offering: Offer?

    let credentials: CredentialSession

    /// The accounts kept for the site whose sign-in box has the caret, and
    /// where that box is — a list hangs from it, and a click fills the form.
    /// Nothing is put into a page until you have pointed at it.
    @Published var suggesting: Suggesting? {
        didSet {
            // Rows joining the list while one is lit (Apple Passwords answers
            // after it is up): the light stays on the same row, not the same
            // place, which is now another account's.
            if let old = oldValue, let at = old.lit, var list = suggesting, list.tab == old.tab, list.lit == at,
               old.choices.indices.contains(at), list.choices != old.choices {
                list.lit = list.choices.firstIndex(of: old.choices[at])
                suggesting = list
            }
            // The offer to use Apple Passwords went without a click on it
            // or its ✕: counted, and after twice it isn't made again.
            guard let site = oldValue?.appleOffer, suggesting?.appleOffer != site else { return }
            if credentials.offerAnswered { credentials.offerAnswered = false } else { credentials.appleOffer.unanswered() }
        }
    }

    /// Escape put the list away: for this tab, while the caret stays in the
    /// box it was in (`Tab.fieldVisit`). `suggesting` is kept, and goes on
    /// following the box and taking late answers, only not drawn: a scroll or
    /// Apple Passwords' answer doesn't bring it back, and ↓ does, as it now is.
    @Published var accountsAway: AccountsAway?

    // MARK: - cards (Cards.swift)

    /// A card typed into a page and sent, waiting to be offered a place in
    /// the keychain: held in memory only until you answer, or two minutes.
    @Published var cardOffering: CardOffer?

    /// Bumped when Settings' list of cards or addresses should read again.
    @Published var cardsChanged = 0

    /// Pairing with Apple Passwords from under a sign-in box: the card that
    /// takes the code, over the page it was asked from. Native, never in the
    /// page; the page learns nothing of it.
    @Published var applePairing: ApplePairing?

    let signIn: SignInServices

    let passwordList: PasswordList

    // One state keeps closing History from leaving its clearing controls open.
    @Published var recallMode: RecallMode?

    /// Downloads as a card floating by its button (see DownloadsFloat).
    @Published var downloadsHanging = false

    @Published var recallHunt = ""

    /// Said when the History menu's last few places change. The menu alone
    /// watches it (RecentlyVisited, in App.swift): passed on as the window's
    /// own change, as it was, every page that finished loading drew the
    /// whole window again, the menu bar and every row of the column with it
    /// — on the main thread, while the new page's frames waited for it to
    /// let them in (idea 1327, `python3 Tests/nav_click.py --tabs 150 --cost 10`).
    let recentMenu = RecentMenu()

    @Published var asking: CaptureAsk?
    let prompts = SitePrompts()

    // MARK: - pinning

    /// The pinned tab whose letter is being typed over, in place. There is no
    /// dialog: pinning happens at once, with a letter guessed from the address,
    /// and that letter arrives selected so the next keystroke replaces it.
    @Published var editingPin: Tab.ID?
    /// The pin folder whose name is being typed (see PinFolders.swift).
    @Published var editingPinFolder: UUID?

    var pairChangingKind = false

    // MARK: - the address, in the tab itself

    /// Clicking the tab you are already on turns it into the address, short
    /// form, ready to be changed.
    @Published var editingTab: Tab.ID?

    @Published var tabDraft = ""
    /// Set while that field is being used to name the tab rather than to go
    /// somewhere: the same field, the same keys, a different thing at the end.
    @Published var renamingTab = false
    /// What the field in the tab offers as you type, as ⌘L's does (#534),
    /// and the row the arrow keys are on.
    @Published var tabOffers: [Suggestion] = []
    @Published var tabPicked: Int?
    let tabEditor = TabEditor()

    // MARK: - saying so

    /// A line that rises from the bottom, says one thing, and leaves.
    @Published var announcement: String?
    /// The file a "Saved …" line is about: clicked, the line shows it in
    /// the Finder, and it stays long enough to be clicked.
    @Published var announcedFile: URL?
    /// The tab a line is about, which a click on the line goes to: a link
    /// just opened behind the folded column (#1897).
    @Published var announcedTab: Tab.ID?
    /// Set for a download's line only, which has a mark and stays longer.
    @Published var announcedSymbol: String?
    /// The last link opened behind its page (see noteLink), for that line.
    var openedBehindLast: Tab.ID?
    /// Downloads while they happen (see Fetching.swift).
    let fetches: Fetches

    let transfers = WindowDownloads()
    private(set) lazy var exportReports = makeExportReports()
    /// A new download's file on its way to the downloads button.
    @Published var flight: DownloadTrip?
    /// The tab at the window's edge a flight lands in, the column folded away.
    @Published var downloadsEdge = false
    /// The downloads button's pulse: as a download begins, or, after a
    /// flight, as it lands.
    @Published var doorBeat = 0
    /// The downloads button this window shows, for a flight to aim at.
    let doorSpot = DoorSpot()

    /// Tabs you closed, newest last, so ⌘⇧T can put them back where they were
    /// and the History menu can offer them by name.
    @Published var ghosts: [Ghost] = []

    var closedTabs = ClosedTabHistory()

    let pageReads = OneShotSubscriptions()
    var bag = Set<AnyCancellable>()

    /// The minute-by-minute look for tabs to put to sleep, and the ear for
    /// macOS saying memory is short. See Sleep.swift.
    var dozing: Timer?
    var pressure: DispatchSourceMemoryPressure?
    /// Questions asked by a page of the pair on screen, each drawn over its
    /// own page, oldest first (see Dialogs.swift).
    @Published var paneQuestions: [PaneQuestion] = []

    /// During a package handoff, only the latest inspection request for
    /// the window can act on its current page.
    var pendingInspection: AnyCancellable?

    /// The Chrome Web Store's pages, told when installs come and go. See StoreRelay.swift.
    var storeWatch: AnyCancellable?
    var hush: DispatchWorkItem?
    var zoomShown = 100
    var remembering = false
    /// Spaces (see Spaces.swift): every one, the one on screen, and the
    /// rows of tabs of the others.
    /// The window's profile's spaces only: another profile's never show
    /// here (see Profiles.swift).
    @Published var spaces: [Space]
    /// The profile this window is in, for its whole life: its spaces, its
    /// sign-ins, its history and bookmarks.
    let profileID: UUID
    @Published var spaceID = Space.firstID {
        didSet {
            guard spaceID != oldValue else { return }
            typing.query.cancel()
            typing.tabQuery.cancel()
            typing.pastSearches = nil
        }
    }
    let spaceMotion = SpaceTransition()
    /// The space a click or ⌃1–⌃9 is on its way to (goToSpace), from the
    /// moment it is asked for: the wash and the space buttons follow it at
    /// once, where spaceID comes only once the rows stand still, up to most
    /// of a second later. Published, unlike spaceComing, which a swipe sets
    /// at every step; this changes once a switch.
    @Published var spaceHeading: UUID?

    var parked: [UUID: Parked] = [:] {
        didSet { cachedDirectory = nil }
    }

    @Published var makingSpace = false {
        // Off the card by any way but Create (a swipe or a jump to another
        // space): the folder it was being made from is forgotten with it, so
        // the next New Space… is an ordinary one (SpaceFolders.swift).
        didSet {
            if oldValue, !makingSpace { cancelSpaceCreation() }
        }
    }
    /// Every space's column laid out side by side beside this one
    /// (SpacesSpread.swift), from the button at the foot.
    @Published var spacesSpread = false
    /// The panels going away (SpacesSpread.swift): back under the first,
    /// then lifted off, before spacesSpread itself is let go.
    @Published var spreadClosing = false
    /// What the room beside the tray shows while the spaces are out
    /// (SpacesSpread.swift): every space's panel, or one of Search's own
    /// pages in a single panel in their place, from the tray's buttons.
    @Published var spreadShows: SpreadPlace = .spaces
    @Published var spreadZoom: CGFloat = 1
    /// The bookmarks folder the space being made comes from, shown at the
    /// foot of the new-space card (see SpaceFolders.swift).
    @Published var spaceFromFolder: Bookmark?
    /// A link's page, peeked at over this one (see Peek.swift).
    @Published var peekTab: Tab?
    /// The peeked pages under it, bottom first: a new window the peek in
    /// front asks for opens as another peek over it, and the ones before
    /// stay in sight, fanned down and left (see PeekLayer).
    @Published var peekBelow: [Tab] = []
    /// How far two fingers spreading on the peek are towards opening it as a
    /// tab, 0 to 1 (see PageView.magnify): the panel grows with it.
    @Published var peekPinch: CGFloat = 0
    /// The peek grown to the page's whole size, on its way to being the tab.
    @Published var peekFill = false
    /// The tab the peek was opened from: it wears the peek's icon while the
    /// peek is open (see PeekBadge).
    @Published var peekFrom: UUID?
    /// The stacks waiting on tabs that aren't in front: a tab keeps its own,
    /// bottom first, and it comes back with the tab (see Peek.swift). Never
    /// the tab whose peek is in front.
    @Published var parkedPeeks: [Tab.ID: [Tab]] = [:]
    /// Every peek in the window laid out as pictures, like Mission Control
    /// (see PeekMission.swift): the stack in front and those waiting on
    /// their tabs. Off unless opened from the peek's button.
    @Published var peekMission = false

    // MARK: - beginning and ending

    /// In SwiftUI's own window rather than one made for it (see Windows.swift).
    var inScene = false
    /// Its window, once it has one.
    weak var window: NSWindow? {
        didSet {
            if oldValue !== window {
                stopAwayWatch()
                playback.windowWasParked = window.map(Self.windowParked) ?? false
            }
            if window != nil {
                shut = false
                applyWindowLevel()
            }
        }
    }
    /// Its window closed and kept: the last one, closed with the app running.
    /// Its tabs sleep meanwhile (see sleepShut); back, the ones it shows wake.
    var shut = false {
        didSet { if oldValue, !shut { wakeShown() } }
    }
    /// The tabs sleepShut has still to put to sleep, one at a time; nil
    /// when it isn't going.
    var shutting: [Tab]?
    /// Out of sight behind another profile's window that has taken its
    /// place, with profiles in one window (see OneWindow.swift): kept as it
    /// is, its pages loaded, until a space of its profile is chosen again.
    var tucked = false
    /// The merged window it is one of, with profiles in one window: the
    /// windows of different profiles that take turns in one place.
    var mergeID: UUID?
    /// Its window closed for good, with others open (see closeAll): it
    /// writes nothing from here on. A write still waiting (rememberSession)
    /// found its row empty, and told every other window it had no pins.
    var retired = false

    /// Its window fills the screen. macOS takes the window's buttons away
    /// then, so the room kept for them at the top goes too (idea 184).
    @Published var fullScreen = false {
        didSet { applyWindowLevel() }
    }

    /// Native macOS always-on-top mode for this window (#1974): raises
    /// `window.level` to `.floating` so it stays above ordinary windows of
    /// other apps while remaining interactive.
    @Published var alwaysOnTop = false {
        didSet { applyWindowLevel() }
    }

    /// How far down the top bars sit in full screen while macOS has its menu
    /// bar and the bar with the window's buttons brought down over the top:
    /// they move down with it instead of lying under it (see
    /// FullScreenReveal). Zero when nothing is revealed.
    @Published var revealInset: CGFloat = 0

    /// True while the pointer at the top screen edge brought down macOS's
    /// auto-hidden desktop menu bar over a top-snapped window.
    @Published var desktopMenuDropped = false
    /// Test override for whether the screen's desktop menu bar is auto-hidden.
    var testAutoHiddenMenuBar: Bool?

    /// The extension a popup window was opened for (windows.create with
    /// type "popup"), or nil for a browser window. Such a window is small,
    /// the page under a thin line with its site; it is never saved, never
    /// brought back, and never the window menus act on (see Windows.swift).
    var extensionPopup: String?
    /// A sized website pop-up, kept separately from an extension's identity.
    let websitePopup: Bool
    /// The profile's window of private tabs (Settings › Tabs › Open private
    /// tabs in a separate window): every tab in it is private, it keeps
    /// nothing, and it has no spaces of its own, its space being only its
    /// profile's home (see Browsers.privateWindow).
    let privateWindow: Bool

    /// Its saved state, for a window other than the oldest (see Windows.swift).
    var record = WindowRecord()
    /// Whether its rows are the session files' — the oldest window's — or
    /// its own line in windows.json.
    var usesFiles = false
    /// Whether it has taken in the open tabs every window lists, and says
    /// its own to the others (see Twins.swift); and whether it is about to.
    var twinsJoined = false
    var twinsDue = false

    /// The first window restores the previous session from disk.
    init(record: WindowRecord?, websitePopup: Bool = false, privateWindow: Bool = false,
         dependencies: WindowDependencies) {
        self.privateWindow = privateWindow
        self.websitePopup = websitePopup
        prefs = dependencies.preferences
        fetches = dependencies.fetches
        curtain = dependencies.curtain
        floater = dependencies.floater
        pageServices = dependencies.pages
        webPermissions = dependencies.permissions
        pageCaptures = dependencies.pageCaptures
        screenshots = dependencies.screenshots
        linkSharing = dependencies.linkSharing
        routes = dependencies.routes
        shortcuts = dependencies.shortcuts
        contactOffers = dependencies.contactOffers
        menuProbe = dependencies.menuProbe
        meetingClock = dependencies.meetingClock
        popovers = dependencies.popovers
        fileTransfers = dependencies.fileTransfers
        automation = dependencies.automation
        findSession = FindSession(page: dependencies.pageFind)
        typing = FieldState(worker: dependencies.addressWorker)
        credentials = CredentialSession(settings: dependencies.defaults)
        windows = dependencies.windows
        draws = dependencies.draws
        tabText = dependencies.tabText
        barProbe = draws.enabled ? BookmarkBarProbe() : nil
        columnProbe = draws.enabled ? ColumnProbe() : nil
        defaults = dependencies.defaults
        signIn = dependencies.signIn
        passwordList = PasswordList(library: dependencies.signIn.library)
        otherDevices = dependencies.otherDevices
        let stores = dependencies.profile
        profileStores = stores
        profileID = stores.id
        bookmarks = stores.bookmarks
        let loaded = stores.spaces()
        spaces = loaded
        spaceID = WindowStart.space(in: loaded.map(\.id), usesSpaces: dependencies.preferences.usesSpaces,
                                    home: stores.profiles.profile(stores.id).home)
        super.init()
        // A pop-up never owns a session file. Among ordinary windows it
        // belongs to the oldest one in the profile.
        usesFiles = regularWindow && (record == nil || !windows.all.contains {
            $0.profileID == stores.id && $0.usesFiles && !$0.isPopup
        })
        dependencies.launch.open(self)
        startWindow(record: record, shown: dependencies.shown)
    }

    var ownBoxWatch: OwnBoxWatch?

    /// The active row owns its tab and group order. Rebuilt only on demand.
    var indexedRow: TabRowIndex?

    @Published var commandHeld = false
    /// The spaces' key held (⌃, or ⌘ with ⌘1–⌘9 on the spaces), for their
    /// numbers on the space buttons (idea 1451).
    @Published var spaceKeysHeld = false

    /// A space changes its whole row at once, so remember the asynchronous
    /// request until WebKit answers, even if the row has since come back.
    var spaceFloat = SpaceFloatRequest()

    /// The tab whose video Search last sent to macOS's picture in picture
    /// (Settings › General › The floating video), to bring back when you
    /// return to it, as Search's own window lands.
    var pictured: Tab.ID? {
        didSet {
            guard pictured != oldValue else { return }
            playback.picturedFrame = nil
            playback.scrolledOut = false
        }
    }
}
