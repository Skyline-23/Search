import Combine
import XCTest
@testable import Search

/// Settings read again while Search runs (Preferences.reread): only the look
/// and layout of the tabs, the sidebar and the window, read the way launch
/// reads them; a protection written from outside waits for the next launch,
/// a line this build can't read is left alone, and a line taken out stays out.
@MainActor
final class FollowFileTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// The list agreed on #736. A setting added here is a choice to read
    /// for the reviewer, so the test names every one.
    func testOnlyTheLookAndLayoutAreReadAgain() throws {
        let file = RepositoryFiles.root.appendingPathComponent("Sources/Search/Features/Settings/Prefs.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "func reread()"))
        let end = try XCTUnwrap(source.range(of: "func take<", range: start.upperBound..<source.endIndex))
        let read = Set(source[start.upperBound..<end.lowerBound].components(separatedBy: "take(\\.").dropFirst()
            .map { String($0.prefix { $0.isLetter || $0.isNumber }) })
        XCTAssertEqual(read, [
            "look", "navigationLeft", "sidebar", "sidePosition", "sideHides", "roomyTabs", "sideIcons", "sideWidth",
            "sidePanelWidth", "cards", "glyph", "tabsGive", "showsTabShortcuts", "copiesSelectedTabAddresses", "showsGroupColourBelowTabs", "showsPullRequestStatus", "bookmarksBar", "alwaysShowsDownloads",
            "foldsToIcons", "instantMotion", "compactStrip",
            // Look and layout settings added since, each read again as it was
            // added: the column's slide, buttons at the top, the card in full
            // screen, the address bar and its width, the scroll bars, the glass window and the
            // Liquid Glass tab, the bounce, and ⌘1–⌘9 for spaces.
            "slidesColumn", "liveReflow", "doorsUp", "cardsInFullScreen", "squareFolded", "addressLine", "scrollbarsFade", "addressWidth", "glass", "glassPages", "glassDark", "showsSpotifyPlayer", "expandPlayers", "spotifyRowStyle", "glassGrain", "peekMissionControl",
            "glassClear", "glassStyle", "liquidTabs", "bounces", "spacesOnCommand",
            // The Liquid Glass tab on the live pinned square too (#2060).
            "liquidPins",
            // Themes: the empty tab's background is part of the look.
            "homeTheme", "homeThemeImage", "homeTuning", "homeThemeBehindSidebar",
            // The column narrowed to icons, and the sidebar button beside the
            // window's buttons (#1360, #1351).
            "narrowed", "narrowsToIcons", "foldButton",
            // Back, forward and reload in that strip (X, 15 Dec).
            "stripHelm",
            // Only ⌘S brings the folded column back.
            "foldStaysPut",
            // Icons only: the close button in the middle of the tile (#1972).
            "iconCrossInMiddle",
            // Icons only: the close button on every tab (#2364).
            "iconCrossOnEvery",
            // The column turned by ⌘S rather than chosen, undone when the
            // switch goes off (#1882).
            "iconsTurnedByFold",
            // The bookmarks bar at the top of the sidebar (#1390).
            "bookmarksInSidebar",
            // A sidebar bookmark goes to its open tab (#2764).
            "sideBookmarksReuse",
            // A click on the tab you're on edits its address only (idea 951).
            "tabClickAddressOnly",
            // The bookmarks bar only on new tabs (idea 1082).
            "bookmarksNewTabOnly",
            // A click on the tab you're on keeps its name (idea 1076).
            "tabClickKeepsName",
            // Double click to rename (#1601).
            "tabClickRenames", "tabsOutPinless",
            // Icons only on the bookmarks bar (idea 980).
            "bookmarksIconsOnly",
            // The address bar above the page or in the sidebar (#15).
            "addressPlace",
            // The address field can float while the bar stays visible (#2200).
            "floatingAddressOnCommand",
            // A double click beside the tabs acts as the title bar (idea 1447).
            "tabRowDoubleClickLikeTitleBar",
            // The window's buttons beside the tabs in full screen (idea 1679).
            "lightsInFullScreen",
            // The menu bar over the page in full screen (#2112).
            "menuBarOverPage",
            // The hidden column floats as a card edge to edge (#1952).
            "floatingColumn",
            // Clear keeps the tab you're on (#1976).
            "clearKeepsFront",
            // Pinned extensions at the address (#1793).
            "extensionsAtAddress",
            // The extensions' puzzle up in the column's top row.
            "extensionsAtTop",
            // Bigger pinned squares with Roomier tabs (idea 1484).
            "roomySquares",
            // Arc's address bar: only the site, and a row on each page of a split.
            "siteOnlyAddress", "paneToolbars", "floatingAddressOnClick",
            // The address bar in the page's colour with the whole address.
            "pageColourAddress",
            // The toolbar beside the Side Panel, and the panel's own.
            "panelToolbarBeside", "panelToolbar",
            // The side panel's website kept when it closes.
            "keepsPanelSite",
            // Back, forward and reload spaced out in their own row (#2335).
            "evenHelm",
            // The empty column under the tabs keeps the window still (#2475).
            "columnStill",
            // ⌘ and the wheel zoom the page (#2451).
            "wheelZoom",
            // Pinned squares' size and corners (#2524).
            "pinCorner", "pinSize",
            // A ring on kept-awake tabs (#2453).
            "ringsKeptAwakeTabs",
            // The opened icons as one pill per tab (#2483).
            "openedIconPills",
            // Open pins under a folded pin folder (#1603).
            "folderKeepsOpen",
            // Arc-style sidebar polish.
            "arcSidebar",
        ])
    }

    func testEachApplicationObservesOnlyItsOwnAppearanceChangesUntilRelease() throws {
        let updates = PassthroughSubject<Void, Never>()
        var subscriptions = 0
        var cancellations = 0
        var environment = PreferenceEnvironment.isolated
        environment.appearanceChanges = updates
            .handleEvents(receiveSubscription: { _ in subscriptions += 1 }, receiveCancel: { cancellations += 1 })
            .eraseToAnyPublisher()
        var prefs: Preferences? = isolatedPreferences(environment: environment)
        weak var observed = prefs
        let other = isolatedPreferences()
        prefs?.followFile()
        prefs?.followFile()
        other.followFile()
        XCTAssertEqual(subscriptions, 1)
        let initial = try XCTUnwrap(prefs?.roomyTabs)
        let before = other.roomyTabs
        prefs?.store.set(!initial, forKey: "sidebar.roomy")
        other.store.set(!before, forKey: "sidebar.roomy")
        prefs?.store.set(false, forKey: "shield")
        updates.send(())
        XCTAssertEqual(prefs?.roomyTabs, !initial)
        XCTAssertEqual(other.roomyTabs, before)
        XCTAssertEqual(prefs?.shielded, true)
        prefs = nil
        XCTAssertNil(observed)
        XCTAssertEqual(cancellations, 1)
    }

    func testAProtectionWrittenFromOutsideWaitsForLaunch() {
        let prefs = isolatedPreferences()
        prefs.store.set(false, forKey: "shield")
        prefs.store.set(false, forKey: "tabs.address")
        prefs.store.set(true, forKey: "sidebar.roomy")
        prefs.reread()
        XCTAssertTrue(prefs.shielded)
        XCTAssertTrue(prefs.showsAddress)
        XCTAssertTrue(prefs.roomyTabs)
    }

    func testAFileNothingChangedInSetsNothing() {
        let prefs = isolatedPreferences()
        var sets = 0
        let watching = prefs.objectWillChange.sink { sets += 1 }
        defer { watching.cancel() }
        prefs.reread()
        XCTAssertEqual(sets, 0)
        prefs.store.set("right", forKey: "sidebar.position")
        prefs.reread()
        XCTAssertEqual(prefs.sidePosition, .right)
        XCTAssertEqual(sets, 1)
    }

    func testALineThisBuildCantReadIsLeftAlone() {
        let prefs = isolatedPreferences()
        prefs.store.set("right", forKey: "sidebar.position")
        prefs.store.set("dark", forKey: "look")
        prefs.reread()
        // A place a newer build offers, and a typo.
        prefs.store.set("middle", forKey: "sidebar.position")
        prefs.store.set("Dark", forKey: "look")
        prefs.reread()
        XCTAssertEqual(prefs.sidePosition, .right)
        XCTAssertEqual(prefs.look, .dark)
        XCTAssertEqual(prefs.store.string(forKey: "sidebar.position"), "middle")
        XCTAssertEqual(prefs.store.string(forKey: "look"), "Dark")
    }

    func testALineTakenOutPutsTheDefaultBackAndStaysOut() {
        let prefs = isolatedPreferences()
        let keys = ["layout.cards", "look"]
        prefs.cards = false
        prefs.look = .dark
        keys.forEach(prefs.store.removeObject)
        prefs.reread()
        XCTAssertTrue(prefs.cards)
        XCTAssertEqual(prefs.look, .system)
        XCTAssertEqual(keys.filter { prefs.store.object(forKey: $0) != nil }, [])
    }
}
