import SwiftUI
import WebKit
import Combine

/// The observable state for one window. Actions live beside the feature that owns them.
@MainActor
final class Browser: NSObject, ObservableObject {
    /// Where the run of tabs across the top is in the window, from its top
    /// left corner, and whether it holds more than it shows: a mouse's
    /// wheel over it turns it sideways then (WheelSteps.sideways, idea 1702).
    var topRun: (frame: CGRect, overflowing: Bool) = (.zero, false)
    /// With groups on, every change to the row ends with it put back in the
    /// order it is shown in (see arrangeGroupedTabs): a tab made by a link,
    /// Peek, the little window or Move to Space lands wherever its own code
    /// puts it, and is then taken to its group or out of the groups' way.
    /// ⌘1–9, ⌃Tab and the extensions' tab indexes read this row, so it and
    /// what is on screen never disagree.
    @Published var tabs: [Tab] = [] {
        didSet {
            // What was worked out from the row goes with it (see grouped, active).
            groupedRow = nil
            activeHit = nil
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
    @Published var splits: [TabSplit] = [] {
        // A pair taken apart can leave a peek's tab off screen.
        didSet { if peekTab != nil { followPeek() } }
    }
    /// Named tab sections in the current space, in display order.
    @Published var tabGroups: [TabGroup] = [] {
        didSet { groupedRow = nil }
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
            // The tab just left is the tab just looked at. Whether a tab has
            // gone unwatched long enough to sleep is counted from here, not
            // from when it was first picked.
            // A question the page asked while it was in the background.
            if let id = activeID, id != oldValue, let held = heldDialogs.removeValue(forKey: id) {
                DispatchQueue.main.async { held.forEach { $0.present() } }
            }
            guard oldValue != activeID else { return }
            if prefs.usesTabGroups {
                let folded = Set(tabGroups.filter(\.collapsed).map(\.id))
                if !folded.isEmpty, tabs.contains(where: { tab in
                    (tab.id == oldValue || tab.id == activeID) && tab.groupID.map(folded.contains) == true
                }) { foldedPicks += 1 }
            }
            leavePrivateWords()
            if let oldValue { tabs.first { $0.id == oldValue }?.built?.clearMessageCodeHint() }
            cameFrom = (oldValue, ProcessInfo.processInfo.systemUptime)
            // Previous and Next Visited Tab's trail. A pair is one place,
            // under its first page, so focus moving within it adds nothing.
            if let id = activeID {
                tabJumps.visit(prefs.splitView ? splits.first { $0.contains(id) }?.left ?? id : id)
            }
            // A Meet call left gets Meet's own little window, as in Chrome;
            // the one come back to loses it (see MeetPiP.swift).
            MeetPiP.switched(from: oldValue.flatMap { id in tabs.first { $0.id == id } },
                             to: activeID.flatMap { id in tabs.first { $0.id == id } })
            // A tab with a peek waiting on it comes back with it; the one in
            // front over another tab waits on its own (see Peek.swift).
            if let id = activeID, !parkedPeeks.isEmpty { switchPeeks(to: id) }
            followPeek()
            // Going to another tab ends a page's run of links (see
            // placeForLink) — but with links opened in front beside their
            // page, not going between the page and the tabs it opened: each
            // of them is in front as it opens, and you go back to the page
            // for the next.
            if !(frontLinksBeside && linkRun.map({ run in
                [oldValue, activeID].allSatisfy { $0 == run.opener || $0.map(run.opened.contains) == true }
            }) == true) {
                linkRun = nil
            }
            if veiling { stopHiding() }
            if snapping { stopSnapping() }
            if styling != nil { styling = nil }
            if displayTab?.id == oldValue { cancelDisplay() }
            if decideTab?.id == oldValue { settleCapture() }
            clearTabSelection()
            // What was found belongs to the page just left; the words typed
            // go on to be looked for on this one.
            invalidateFindPage(retryOnActiveTab: true)
            guard let old = oldValue else { return }
            linkStatus.dismiss()
            let left = tabs.first { $0.id == old }
            left?.touch()
            // Let the caller finish using its tab indexes before removing
            // the field. A draft, a split or a page now owns a real tab.
            if let left, left.isFloatingPlaceholder, activeID != nil, typed.isEmpty {
                DispatchQueue.main.async { [weak self, weak left] in
                    guard let self, let left, left.isFloatingPlaceholder,
                          let active, active !== left, !splits.contains(where: { $0.contains(left.id) })
                    else { return }
                    close(left)
                }
            }
            if prefs.splitView, let pair = splits.first(where: { $0.contains(old) }),
               activeID.map({ !pair.contains($0) }) ?? true {
                for other in tabs where pair.others(than: old).contains(other.id) { other.touch() }
            }
            // The page to come back to, when the pair is chosen again.
            if prefs.splitView, let id = activeID,
               let index = splits.firstIndex(where: { $0.contains(id) }), splits[index].focused != id {
                splits[index].focused = id
            }
            // The switcher's order and pictures, most recently used first.
            // Focus moving within a pair isn't leaving it; a pair left is
            // one entry, under its first page.
            let departed: Tab?
            if prefs.splitView, let pair = splits.first(where: { $0.contains(old) }) {
                if let id = activeID, pair.contains(id) { return }
                departed = tabs.first { $0.id == pair.left }
            } else {
                departed = left
            }
            tabSwitcher.cancel()
            if let departed {
                tabSwitcher.left(departed, alive: Set((tabs + parkedTabs).map(\.id)), current: activeSplit?.left ?? activeID)
            }
        }
    }

    let tabSwitcher = TabSwitcher()

    var tabJumps = TabJumps()

    /// The tab whose page is currently out in the little window. Nothing
    /// floating means no window: the two are checked against each other rather
    /// than trusted to stay in step.
    @Published var floating: Tab.ID? {
        didSet {
            if floating != oldValue { floatingFrame = nil }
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

    var playerHolds = PlayerHolds()

    /// Everything there is to set. Held here so the whole window redraws when
    /// one of them changes.
    let prefs = Shared.prefs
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
            if !folded { floatingSidebarHeld = false }
            if folded != oldValue, !isPopup { Browsers.saveSoon() }
        }
    }
    /// The window's pins left out of its column and its strip: a window of
    /// open tabs alone, as one a tab was dragged out to is in Arc (see
    /// Pinless.swift). Written down with the window, as the fold is.
    @Published var pinless = false {
        didSet {
            guard pinless != oldValue, !isPopup else { return }
            Browsers.saveSoon()
            leaveHiddenPin()
        }
    }
    @Published var peeking = false {
        // Going back in, the column still lies over the page while it
        // slides, and the page under it hears nothing until it has gone
        // (see covers).
        didSet {
            guard !peeking else { return }
            floatingSidebarHeld = false
            if oldValue { columnGoneAt = ProcessInfo.processInfo.systemUptime + Motion.columnAway }
        }
    }
    /// A keyboard reveal stays out when the pointer leaves the column.
    var floatingSidebarHeld = false
    /// When the folded column last put back in is off the page: the end of
    /// its slide, on the system's uptime clock.
    var columnGoneAt: TimeInterval = 0
    /// ⌘S on its way to folding the column: the page already has the room,
    /// the column has not moved yet (see Browser.toggleFold).
    @Published var foldingAway = false
    /// ⌘S folding the column away on glass: the column keeps the glass it
    /// sat on until it has gone (see Browser.columnGlass, idea 1317).
    @Published var leavingOnGlass = false
    var leaveTicket = 0
    /// ⌘S taking the column to icons only or back (Preferences.shrinks):
    /// its width glides, and the other spaces' rows kept out of sight for a
    /// swipe (SideBar.others) are left out meanwhile (idea 927).
    @Published var columnTurning = false
    var turnTicket = 0
    var foldTicket = 0
    /// The column kept in its place while it fades out or in (see
    /// Browser.moveColumn and Motion.fadesColumn).
    @Published var fadeHeld = false
    var fadeTicket = 0

    /// The address field, raised over a page by ⌘L. A blank tab shows it
    /// without being asked — there is nothing else for that tab to show.
    @Published var editing = false {
        // The field put away takes its chip with it.
        didSet {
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
            suggester.stop()
            engineWords = ("", [])
            pastSearches = nil
            guess()
        }
    }

    let typing = FieldState()

    /// Bumped when what was typed isn't an address and can't be searched for.
    @Published var refusals = 0
    /// Bumped whenever the cursor should go back into the field.
    @Published var focusRequest = 0 {
        didSet { focusAsked = CACurrentMediaTime() }
    }
    /// When the field was last asked for the keys and hasn't taken them yet.
    var focusAsked: CFTimeInterval?
    /// What was typed in that moment, for the field once it has the keys.
    var heldKeys: [NSEvent] = []

    /// True while the field is a switcher rather than an address bar. ⌘K asks
    /// one question — which of the pages I already have open — and answering it
    /// with somewhere you went last week would be answering a different one.
    @Published var summoning = false
    /// True between the first ⌘K and letting go of ⌘.
    var cycling = false

    /// See active. Let go of whenever the row changes.
    var activeHit: Tab?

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
    /// What Find a setting held in each Settings tab, for the tab to have
    /// it again when it is gone back to (SettingsPanel.tabID). Not
    /// published: only the panel reads it, as it appears.
    var settingsQueries: [UUID: String] = [:]
    /// How far down each Settings tab's sections were read, and which of
    /// their Advanced were open, for the tab to open there again when it is
    /// gone back to: only the tab on screen is drawn, and it came back at
    /// the top of its section (reported by email). Not published either.
    var settingsScrolls: [String: CGFloat] = [:]
    var settingsAdvanced: [UUID: Set<SettingsPanel.Page>] = [:]

    /// What is looked for and what the page answered, kept apart in
    /// `seeking` for the find bar alone to watch: published here, every
    /// letter typed into Find drew the whole window again, every row and pin.
    let seeking = FindState()

    let pageFind = PageFind()
    let findIndicator = FindIndicator()

    var findSpec: FindSpec?
    /// Goes up whenever what is looked for, or the page it is looked for on,
    /// changes: an answer for an older one is dropped.
    var findGeneration: UInt64 = 0
    /// One question to the page at a time. Letters typed while it answers
    /// wait here, and only the last of them is asked next: on a long page
    /// every letter would otherwise queue a whole search of its own.
    var findAsking: UInt64?
    var findAsked: UInt64 = 0
    /// A new search not yet asked, and Next / Previous presses not yet sent.
    var findFresh = false
    var findSteps = 0
    var resettingFind = false
    weak var findWeb: WKWebView?

    /// ⌘F on the Settings tab: its Find a setting field takes the keys.
    @Published var settingsFind = 0

    // MARK: - taking things off pages

    let curtain = Shared.curtain

    let floater = Shared.floater
    /// True while the pointer is picking things to hide.
    @Published var veiling = false
    /// The tab doing the picking, which is not always the one in front.
    weak var picking: Tab?
    /// True while Capture…'s layer is over a page (see Snap.swift).
    @Published var snapping = false
    /// The tab it is over.
    weak var snapTab: Tab?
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

    var credentialOfferRevision = 0
    var appleOfferExpiry: UUID?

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
            if offerAnswered { offerAnswered = false } else { applePasswordsOffer.unanswered() }
        }
    }
    /// The offer's row or its ✕ was clicked: not counted as unanswered.
    var offerAnswered = false
    /// Where "Use your Apple passwords?" was offered and answered
    /// (ApplePasswordsOffer). A test gives its own.
    var applePasswordsOffer = ApplePasswordsOffer(store: Store.settings)

    /// Escape put the list away: for this tab, while the caret stays in the
    /// box it was in (`Tab.fieldVisit`). `suggesting` is kept, and goes on
    /// following the box and taking late answers, only not drawn: a scroll or
    /// Apple Passwords' answer doesn't bring it back, and ↓ does, as it now is.
    @Published var accountsAway: AccountsAway?

    /// Set once you have picked, so the list doesn't come straight back for
    /// the box you are still in. Cleared when the caret leaves the boxes.
    var pickedInto: Tab.ID?
    /// The list is taken down a beat after the caret leaves, not the same
    /// instant: clicking a row can take the caret out of the page first, and
    /// a list that vanished on the way down would never be clicked.
    var lowering: DispatchWorkItem?
    /// The page whose accounts were last looked up for the box the caret is
    /// in. The box reports where it is on every frame of a scroll so the
    /// list can follow it; the keychain is asked once per box, not per frame.
    var looked: (tab: Tab.ID, host: String, clear: Bool, name: Bool, wide: Bool, code: Bool, fill: Tab.Fill?)?
    /// The frame `looked` was for, as CardGate names it ("page" for the
    /// page itself): a card box in a payment frame numbers its boxes from 1
    /// as the page does, and must not be taken for the page's.
    var lookedFrame = "page"
    /// The sign-in box the caret is in, for a list that changes while it is
    /// there: the page's passkeys arrive when they arrive.
    var field: (tab: Tab.ID, spot: CGRect, passwords: Bool, name: Bool, code: Bool)?
    /// Counts the boxes Apple Passwords was asked about: an answer for a box
    /// the caret has left since is dropped.
    var appleAsk = 0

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

    var pairingWatch: AnyCancellable?

    /// The list, without secrets: see `Kept` and `Vault.all()`.
    @Published var saved: [Kept] = []
    @Published var hunting = ""
    /// A Remove All… under way, off the main thread (see `forgetShown`).
    @Published var forgetting = false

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
    var decide: ((WKPermissionDecision) -> Void)?
    /// The tab whose card `decide` answers. Leaving it, or it going away,
    /// refuses the card, as the screen's does: Allow must never reach a page
    /// you are no longer looking at.
    weak var decideTab: Tab?
    /// WebKit's screen-sharing answers: deny (0), screen (1), window (2).
    var decideDisplay: ((Int) -> Void)?
    weak var displayTab: Tab?
    var displayHeld: HeldQuestion?
    var displayRequest: UUID?

    var askedAbout = ""
    var askedRevision: UInt?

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
    // These follow the edit across replacement fields. Keep them with
    // this browser so a later window cannot inherit a stale subscription.
    var tabOffersWatch: AnyCancellable?
    var siteCardWatch: AnyCancellable?
    /// The address the edit began with: nothing is offered for that.
    var tabOriginal = ""
    /// Whether this edit brings the site card under the field: not for a
    /// click with Settings › "Clicking the tab you're on edits its address
    /// only" on; always for Site Information… (SiteCardPanel.follow).
    var tabEditCard = true

    /// A click on the tab you're on, waiting out the double-click time while
    /// Double click to rename could still make it a rename.
    var pendingTabClick: DispatchWorkItem?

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
    let fetches = Shared.fetches

    /// Where and when the pointer last went down in this window, in the
    /// top-left points SwiftUI's frames are in (ContentView.watchKeys): where
    /// a download's flight sets off from (DownloadFlight.swift).
    var lastPress: (at: CGPoint, time: CFTimeInterval)?
    /// A new download's file on its way to the downloads button.
    @Published var flight: DownloadTrip?
    /// The tab at the window's edge a flight lands in, the column folded away.
    @Published var downloadsEdge = false
    /// The downloads button's pulse: as a download begins, or, after a
    /// flight, as it lands.
    @Published var doorBeat = 0
    /// The downloads button this window shows, for a flight to aim at.
    let doorSpot = DoorSpot()

    /// The names extensions asked their downloads to be saved under.
    var namedDownloads: [URL: String] = [:]
    /// Files a page made itself, on their way through Search's own temporary
    /// folder (see Browser.staging).
    var stagedDownloads: [ObjectIdentifier: URL] = [:]
    /// The page each view last loaded again after WebKit handed it an empty
    /// answer (see decidePolicyFor response), so it is asked for only once.
    var emptyAnswerRetried: [ObjectIdentifier: URL] = [:]

    /// Tabs you closed, newest last, so ⌘⇧T can put them back where they were
    /// and the History menu can offer them by name.
    @Published var ghosts: [Ghost] = []

    /// Groups that lost their last tab, kept while a tab they held can still
    /// come back with ⌘⇧T: the first one back brings its group back too.
    var closedGroups: [UUID: (group: TabGroup, at: Int)] = [:]

    /// The bulk close under way, whose tabs are remembered
    /// together (see closingTogether).
    var batching: (id: UUID, kind: CloseKind)?
    /// The last Clear, and the empty tab it left in front: an undo takes
    /// that tab away again while it is still empty.
    var lastClear: (batch: UUID, blank: Tab.ID?)?

    var bag = Set<AnyCancellable>()

    /// The minute-by-minute look for tabs to put to sleep, and the ear for
    /// macOS saying memory is short. See Sleep.swift.
    var dozing: Timer?
    var pressure: DispatchSourceMemoryPressure?
    /// Downloads still under way. See `keep(_:)`.
    var downloading: [WKDownload] = []
    /// alert(), confirm() and prompt() from tabs that weren't in front,
    /// waiting for them to be (see Dialogs.swift).
    var heldDialogs: [Tab.ID: [HeldQuestion]] = [:]
    /// The alert(), confirm() or prompt() up over the window, by the tab
    /// that asked it: it goes with its tab (see Dialogs.swift).
    var askedOver: [Tab.ID: NSAlert] = [:]
    /// The last page that asked over the window, when it was answered, how
    /// many it asked in a row, each the moment the one before was answered,
    /// and whether you told it to stop (Dialogs.swift, showAsked).
    var askedLast: (page: ObjectIdentifier, at: Date, inARow: Int, stopped: Bool)?
    /// Questions asked by a page of the pair on screen, each drawn over its
    /// own page, oldest first (see Dialogs.swift).
    @Published var paneQuestions: [PaneQuestion] = []
    /// Sites asking a tab for a client certificate, and the tabs whose page
    /// you refused one (see ClientCertificates.swift).
    var certificateAsks: [CertificateAsk] = []
    var certificateDeclined: Set<Tab.ID> = []

    /// Downloads from private tabs, which the Downloads list never shows.
    var unlisted: Set<ObjectIdentifier> = []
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
    @Published var spaceID = Space.firstID
    /// The space on its way in while its rows slide into place, before the
    /// column takes it (SpaceSwipe.bring): drawn in the place beside this one.
    var spaceComing: UUID?
    /// The space a click or ⌃1–⌃9 is on its way to (goToSpace), from the
    /// moment it is asked for: the wash and the space buttons follow it at
    /// once, where spaceID comes only once the rows stand still, up to most
    /// of a second later. Published, unlike spaceComing, which a swipe sets
    /// at every step; this changes once a switch.
    @Published var spaceHeading: UUID?
    /// The space this window was just brought to from another profile's
    /// window (OneWindow.join), and when: arriving there is a change of
    /// profile, not of space, so its name isn't put up as a switch's is —
    /// the profile's badge says whose it is (idea 1114).
    var quietArrival: (space: UUID, at: Date)?

    /// Where it lies in the map, in pages from this space: next to the
    /// space it came from, wherever it is among the spaces (mapSlot).
    var comingSlot = 0
    /// Its page, in front already in place of this space's (SplitStage).
    var pageAhead: Tab? {
        didSet { if oldValue !== pageAhead { blankFade = nil } }
    }
    /// The fade bringing New Tab in, until it finishes or the preview changes.
    /// A reversal can return to the same tab before its first fade finishes.
    var blankFade: UUID?
    /// Draw the page and its address together, without updating the whole window.
    let aheadDrawn = SwipeSide()
    /// The key each loose row of the column is drawn under (see rowKey).
    var rowKeys: [Tab.ID: Int] = [:]
    var lastRowKey = 0
    var parked: [UUID: Parked] = [:]
    /// With profiles in one window, the other profiles' spaces past this
    /// window's first (-1) and last (1), as a swipe draws them (PeekBeyond).
    var beyond: [Int: BeyondPage] = [:]
    /// The last row to own this profile's shared pages, across a visit to
    /// a space with separate sign-ins.
    var sharedPinOwner: UUID?
    /// How far the column's rows have followed two fingers sideways, and
    /// whether the card for a new space stands in for them (see SpaceSwipe).
    /// The distance changes with every event of the swipe, so it is kept
    /// apart, for the views that move with it alone (SwipeShift): published
    /// here, each event drew the whole window again, every row and the menu
    /// bar with it. Which way it goes, which decides whether a neighbour's
    /// rows are drawn, is kept apart too (SwipeSide).
    let spaceSwipeOffset = SwipeOffset()
    /// The space's colour between two spaces as the rows go (WashMix.swift).
    let washMix = WashMix()
    let swipeSide = SwipeSide()
    /// How far a stroke toward the card for a new space has gone (CardRing).
    let cardPull = CardPull()
    /// Told when a space is drawn out of its order in the map (comingSlot).
    let mapDrawn = SwipeSide()
    /// How far the column's rows are scrolled, in which space, and how far
    /// down the map draws each space's, its tab in front in the middle
    /// (SideBar.mapPage).
    var columnScrolled: (space: UUID, y: CGFloat)?
    /// Where the column's rows are in its view, for the picture ColumnCarry
    /// slides out: only they move, the strip above and the foot below stand
    /// still. Not published: it changes as the rows are laid out, and must
    /// not redraw the window.
    var columnRows: CGRect?
    var mapScrolled: [UUID: CGFloat] = [:]
    /// What the map was last told of the column's scroll (mapScroll).
    var mapDrew: (fits: Bool, scrolled: CGFloat?) = (true, nil)

    @Published var makingSpace = false {
        // Off the card by any way but Create (a swipe or a jump to another
        // space): the folder it was being made from is forgotten with it, so
        // the next New Space… is an ordinary one (SpaceFolders.swift).
        didSet {
            if oldValue, !makingSpace, spaceFromFolder != nil {
                spaceFromFolder = nil
                afterSpaceCreated = nil
            }
        }
    }
    /// New Space… sliding the card in (SpaceSwipe.slide): the spaces stop
    /// going round (spacesWrap) until it is up, so the card comes in alone.
    var cardComing = false
    /// The blank tab each space with nothing in front opens on, made when
    /// a swipe first draws it (blankAhead) and taken as it lands (frontBlank).
    var blanksAhead: [UUID: Tab] = [:]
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
    /// A tab being sent into the Space being made from its context menu.
    var afterSpaceCreated: ((Space) -> Void)?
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
    /// Which way the last change of space went: 1 to the next, -1 back.
    /// Read by the space's icon as the space changes (SpaceDot), which draws
    /// it again then anyway. Published, it drew the whole window again as a
    /// slide began, the page and the toolbar too, before anything moved.
    var spaceStep = 1

    // MARK: - beginning and ending

    /// In SwiftUI's own window rather than one made for it (see Windows.swift).
    var inScene = false
    /// Its window, once it has one.
    weak var window: NSWindow? {
        didSet {
            if oldValue !== window {
                stopAwayWatch()
                windowWasParked = window.map(Self.windowParked) ?? false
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
    /// The first browser does what is done once for the app.
    private static var booted = false

    /// The first window: yesterday's tabs, from the session files.
    override convenience init() { self.init(record: nil) }

    /// `record`: another window's, from windows.json or ⇧⌘T, or a new
    /// window's, empty.
    init(record: WindowRecord?, websitePopup: Bool = false, privateWindow: Bool = false, signIn: SignInServices) {
        self.signIn = signIn
        self.privateWindow = privateWindow
        self.websitePopup = websitePopup
        // The profile of the space the window shows: the one it was in, or
        // the space the app was last in, for the first window.
        let shown = record?.space ?? Store.settings.string(forKey: "space.current").flatMap(UUID.init) ?? Space.firstID
        let profile = Spaces.profile(of: shown)
        profileID = profile
        let loaded = Spaces.read(profile: profile)
        spaces = loaded
        bookmarks = Profiles.bookmarks(profile)
        // With spaces off, the window is the profile's home: the session and
        // the store that were there before spaces, wherever its dot has been
        // moved to. With them on, the last space is chosen below.
        spaceID = prefs.usesSpaces
            ? loaded.first?.id ?? Space.firstID
            : { let home = Profiles.shared.profile(profile).home
                return loaded.contains { $0.id == home } ? home : loaded.first?.id ?? home }()
        super.init()
        let first = !Browser.booted
        Browser.booted = true
        // The session files of a profile are its oldest window's: the first
        // window's, and a window of a profile no open window is in.
        // A pop-up window never holds a profile's session files.
        usesFiles = regularWindow && (record == nil || !Browsers.all.contains { $0.profileID == profile && $0.usesFiles && !$0.isPopup })
        if first {
            Spaces.seedHistories()
            Shield.shared.enabled = prefs.shielded
            Shield.shared.compile()
            CaptivePortal.shared.setEnabled(prefs.detectsCaptivePortals)
            CustomFilters.shared.start()
            if #available(macOS 15.4, *) { Extensions.of(profileID).start(for: self) }
            if prefs.bench {
                Bench.shared.start(for: self)
            } else if prefs.benchRefused {
                announce("“Let a script drive Search” was turned on outside Settings, and stays off")
            }
            if prefs.agents {
                AgentControl.shared.start()
            } else if prefs.agentsRefused {
                announce("“Let coding agents use Search” was turned on outside Settings, and stays off")
            }
            welcoming = !prefs.welcomed
            newsShowing = WhatsNew.due(prefs: prefs, welcoming: welcoming)
            // Once a day, quietly: is there a newer one?
            Updater.shared.checkIfDue { [weak self] line in self?.announce(line) }
            // With your other Macs, if that is on (see Sync.swift).
            Sync.shared.start()
            // With iCloud, if that is on instead (see ICloudSync.swift).
            ICloudSync.shared.start()
            // An icon that arrives is looked for again by every tab showing
            // that site, in every window, not only the one that asked for it:
            // each puts on its own page's, or its nearest neighbour's.
            Favicons.shared.arrived = { site in
                let lower = site.lowercased()
                for browser in Browsers.all {
                    for tab in browser.tabs + browser.parkedTabs {
                        guard let tabHost = tab.address.flatMap(Favicons.site) else { continue }
                        if tabHost == lower || tabHost == "www." + lower || lower == "www." + tabHost {
                            tab.adoptIcon()
                        }
                    }
                }
            }
            // What a deleted space left behind, if WebKit wouldn't let it go then.
            Spaces.sweep()
        }
        // Asked to stay out of the way: it starts that way (see Fold.swift).
        folded = prefs.sidebar && prefs.sideHides
        // Otherwise as it was left: folded with ⌘S when the window was last
        // open, it is folded again (idea 738). The first window's line is
        // the first in windows.json; another's, or a new one's, is its record.
        if !folded, !websitePopup {
            folded = (record ?? Browsers.read().first)?.folded == true
        }
        // Pins left out as they were, the same way (see Pinless.swift).
        // Set before its rows are read, so a pin in front there is left
        // for a tab the window shows (see the end of init).
        if !websitePopup, !privateWindow {
            pinless = (record ?? Browsers.read().first)?.pinless == true
        }

        // The History menu lists the last few places: a change to those is
        // passed on to the menu, from the history of whichever space is on
        // screen (see recentMenu).
        $spaceID
            .removeDuplicates()
            .map { Spaces.history(for: $0).recentChanges }
            .switchToLatest()
            .sink { [weak self] in self?.recentMenu.objectWillChange.send() }
            .store(in: &bag)

        prefs.$offersMessageCodes.removeDuplicates().dropFirst()
            .filter { !$0 }
            .sink { [weak self] _ in
                self?.tabs.forEach { $0.built?.clearMessageCodeHint() }
            }
            .store(in: &bag)

        // A page's passkeys for under its field, arriving while the caret
        // is already there, or going with the page's request.
        NotificationCenter.default.publisher(for: Passkeys.offeredChanged)
            .sink { [weak self] note in
                guard let self, let web = note.object as? WKWebView, let field, let tab = tab(for: web),
                      tab.id == field.tab
                else { return }
                looked = nil
                hang(from: tab, field.spot, passwords: field.passwords, name: field.name, code: field.code)
            }
            .store(in: &bag)

        // So are the pins.
        NotificationCenter.default.publisher(for: Pins.changed)
            .sink { [weak self] note in
                guard let self, !isPopup, (note.object as? Browser) !== self else { return }
                if note.userInfo?["shared"] as? Bool == true {
                    // Another profile's are nothing to this window.
                    guard (note.userInfo?["profile"] as? UUID) == profileID else { return }
                    return sharedPinsChanged()
                }
                guard let space = note.userInfo?["space"] as? UUID else { return }
                pinsChanged(in: space)
            }
            .store(in: &bag)

        // And, with Same tabs in every window, the open tabs (Twins.swift).
        NotificationCenter.default.publisher(for: Twins.changed)
            .sink { [weak self] note in
                guard let self, (note.object as? Browser) !== self,
                      let space = note.userInfo?["space"] as? UUID else { return }
                twinsChanged(in: space)
            }
            .store(in: &bag)

        // The spaces are every window's: one renamed, added or taken away in
        // another window is so here too.
        NotificationCenter.default.publisher(for: Spaces.changed)
            .sink { [weak self] note in
                guard let self, let all = note.object as? [Space] else { return }
                if websitePopup {
                    if !all.contains(where: { $0.id == self.spaceID }) { window?.close() }
                    return
                }
                guard !isPopup else { return }
                // This profile's alone, in the order the user arranged them.
                let list = Spaces.read(profile: profileID)
                guard list != spaces, !list.isEmpty, all.contains(where: { $0.id == list[0].id }) else { return }
                spaces = list
                // The private window's home gone: the profile's next one,
                // its private tabs where they are.
                if !list.contains(where: { $0.id == self.spaceID }) {
                    if privateWindow { spaceID = homeSpaceID } else { enter(list[0].id) }
                }
            }
            .store(in: &bag)

        // Yesterday's tabs, or one empty one. Either way a web view is built
        // now, which starts a content process while the window is still being
        // drawn — so the first address you type navigates instead of waiting
        // for WebKit to get up.
        defer {
            follow()
            if !isPopup { watchForSleep() }
            // Before the first frame: tabs whose time ran out while Search
            // was quit are gone, rather than drawn and taken away a minute on.
            if !isPopup { closeLeftAlone() }
            // A pin in front of a window that leaves them out: a tab it
            // shows instead, once the window is made (see Pinless.swift).
            if hidesPins { DispatchQueue.main.async { [weak self] in self?.leaveHiddenPin() } }
        }

        if let record {
            // Another window: the space it showed, and its own rows.
            self.record = record
            if prefs.usesSpaces || websitePopup, spaces.contains(where: { $0.id == record.space }) { spaceID = record.space }
            // The first window of its profile this run: its rows, if it
            // brought any (⇧⌘T, last launch's windows.json), are the
            // profile's session files from now on; a new one reads them.
            if usesFiles {
                for (key, row) in record.rows {
                    guard let space = UUID(uuidString: key), spaces.contains(where: { $0.id == space }) else { continue }
                    Session.write(now: true, space: space, row)
                }
                self.record.rows = [:]
            }
        } else if prefs.usesSpaces, spaces.contains(where: { $0.id == shown }) {
            // The space you were in, when there are spaces (see Spaces.swift).
            spaceID = shown
        }
        if record == nil { Spaces.current = spaceID }
        // A website pop-up holds only the page WebKit hands over: no pins,
        // restored tabs or warm pages from other spaces.
        guard !websitePopup, !privateWindow else { return }
        if prefs.reusesSharedPins {
            // The window's line is read only here, where the space on screen
            // can't say who holds the shared pages: one with its own sign-ins.
            if sharesPinPages(in: spaceID) {
                sharedPinOwner = spaceID
            } else if let owner = (record ?? Browsers.read().first)?.sharedPinOwner,
                      spaces.contains(where: { $0.id == owner }), sharesPinPages(in: owner) {
                sharedPinOwner = owner
            }
        }
        restoreSession()
        // The open tabs every window lists, a turn from now: by then a
        // window made for an extension's pop-up is known to be one, and has
        // none of them (see joinTwins).
        if prefs.mirrorsTabs { DispatchQueue.main.async { [weak self] in self?.joinTwins() } }
        // After the first frame, a space a turn: the other spaces' rows are
        // only for a swipe to show beside this one, and made here, every tab
        // of every space was made before the window could draw (see
        // preloadSpaces).
        if prefs.usesSpaces { Links.onceShown { [weak self] in self?.preloadSpaces(gradually: true) } }
    }

    /// The window the floating video's return button last brought forward,
    /// for the bench.
    static weak var returnedTo: Browser?

    /// What was typed into ⌘T's field when it was put away without opening
    /// anything: Escape, a click outside, ⌘W or ⌘T again.
    var launchDraft = ""
    /// Typed over a private page: only another private page gets it back.
    var launchDraftIsPrivate = false

    /// The tab last in front is private, and so is what is in the field.
    /// Kept, as that tab may be out of the row by the time another is in
    /// front: nothing is, for a moment, when a window's only tab moves away.
    var wordsArePrivate = false

    var ownBoxWatch: OwnBoxWatch?

    /// The row by group, worked out once for as long as the row, its groups
    /// and every tab's group and pin stay as they are (Tab.membership): the
    /// column asks for each group's tabs, and with a few hundred tabs in a
    /// dozen groups each asking walked the whole row again.
    var groupedRow: (membership: UInt64, buckets: [UUID?: [Tab]])?

    @Published var commandHeld = false
    /// The spaces' key held (⌃, or ⌘ with ⌘1–⌘9 on the spaces), for their
    /// numbers on the space buttons (idea 1451).
    @Published var spaceKeysHeld = false

    /// A space changes its whole row at once, so remember the asynchronous
    /// request until WebKit answers, even if the row has since come back.
    var spaceFloat = SpaceFloatRequest()

    /// Another app in front: the video comes along, as in Arc (Settings ›
    /// General). Only one lifted this way goes home on its own when Search
    /// comes back.
    var liftedAway = false
    var liftedOffscreen = false
    var windowWasParked = false
    /// Watching the window while the app is left with the window still in view.
    var watchingAwayMove = false
    var awayWatch: NSObjectProtocol?

    /// The tab whose video Search last sent to macOS's picture in picture
    /// (Settings › General › The floating video), to bring back when you
    /// return to it, as Search's own window lands.
    var pictured: Tab.ID? {
        didSet {
            guard pictured != oldValue else { return }
            picturedFrame = nil
            scrolledOut = false
        }
    }
    /// `pictured` went there because its page was scrolled past it: it comes
    /// back when it is in sight again, not when its tab is.
    var scrolledOut = false
    /// The subframe holding `pictured`, when the video lives in an iframe (#851).
    var picturedFrame: WKFrameInfo?
    /// The subframe holding `floating`, when the video lives in an iframe (#851).
    var floatingFrame: WKFrameInfo?

    /// The page as it was when its video went out, for covering the tab with
    /// while it lands.
    var leftAs: (tab: Tab.ID, picture: NSImage)?
    /// The tab covered now, and with what, until its page has settled.
    var landed: (tab: Tab.ID, picture: NSImage)?
    let landing = Settling()

    /// True from ⌘K raising the switcher until ⌘ is let go of; false when it
    /// was raised with ⌘ up.
    var summonHeld = false

    // MARK: - the engine's suggestions

    /// Asks the engine for the words it would suggest, when Settings ›
    /// General › Suggestions from your search engine is on and these words
    /// may leave the Mac (EngineSuggest.sendable). What it said for the
    /// words before stays, those that still fit, until it answers these:
    /// rows that came and went with every key would be a list nobody could
    /// read.
    let suggester = EngineSuggester()
    /// The engine's last words, and what they answered.
    var engineWords: (asked: String, words: [String]) = ("", [])

    var pastSearches: (template: String, words: [String])?
}
