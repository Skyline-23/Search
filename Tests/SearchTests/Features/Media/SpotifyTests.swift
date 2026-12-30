import AppKit
import PlaybackRules
import XCTest
@testable import Search

@MainActor
final class FakeSpotify: SpotifySource {
    var pid: pid_t? = 42
    var permissionReply: SpotifyPermissionReply = .allowed
    var reply: SpotifyReply = .stopped
    var asked: [Bool] = []
    var queries = 0
    var sent: [SpotifyCommand] = []
    var activated = 0
    var holdNextQuery = false
    var heldQuery: CheckedContinuation<SpotifyReply, Never>?

    let polls = false
    var runningPID: pid_t? { pid }
    var timing: MediaTimeline?
    var seeks: [Double] = []

    func permission(pid: pid_t, ask: Bool) async -> SpotifyPermissionReply {
        asked.append(ask)
        return permissionReply
    }

    func query() async -> SpotifyReply {
        queries += 1
        if holdNextQuery {
            holdNextQuery = false
            return await withCheckedContinuation { heldQuery = $0 }
        }
        return reply
    }

    func send(_ command: SpotifyCommand) { sent.append(command) }
    func activate() { activated += 1 }
    func timeline() async -> MediaTimeline? { timing }
    func seek(_ seconds: Double) { seeks.append(seconds) }
}

/// The Spotify app's song at the foot of the sidebar (Spotify.swift):
/// which look at Spotify shows the row, its pause and play, and what it
/// keeps when paused or put away. A stand-in source answers instead of
/// Spotify, so nothing is asked of the app or of macOS.
@MainActor
final class SpotifyTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testAppIconLoadsLazilyPerPlayer() {
        let installed = TestApplicationRoutes()
        let missing = TestApplicationRoutes()
        let one = SpotifyPlayer(source: QuietSpotify(), sessions: nil, applications: installed)
        let two = SpotifyPlayer(source: QuietSpotify(), sessions: nil, applications: missing)
        let path = URL(fileURLWithPath: "/Applications/Example.app")
        let art = NSImage(size: NSSize(width: 16, height: 16))
        installed.installed[SpotifyPlayer.bundleID] = path
        installed.icons[path] = art
        XCTAssertTrue(one.icon === art)
        XCTAssertNil(two.icon)
        installed.icons.removeAll()
        XCTAssertTrue(one.icon === art)
    }

    func testWindowsShareOnlyTheirOwnPlayerAndTemporarySourcesCannotFetchArtwork() {
        let first = isolatedWindows(), other = isolatedWindows()
        let a = first.makeWindow(record: WindowRecord()), b = first.makeWindow(record: WindowRecord())
        defer { a.closeAll(); b.closeAll() }
        XCTAssertTrue(a.windows.spotify === b.windows.spotify)
        XCTAssertFalse(a.windows.spotify === other.spotify)
        XCTAssertNil(first.spotify.artwork)
        let one = SpotifyPlayer(source: QuietSpotify(), sessions: first.proxy.sessions)
        let two = SpotifyPlayer(source: QuietSpotify(), sessions: other.proxy.sessions)
        XCTAssertNotNil(one.artwork)
        XCTAssertFalse(one.artwork === two.artwork)
    }

    func testPlayersKeepTheirOwnPermissionAndTransport() async {
        let allowed = FakeSpotify()
        let denied = FakeSpotify()
        allowed.reply = .playing(SpotifyTrack(title: "Example", artist: "Artist"))
        denied.permissionReply = .denied
        let first = SpotifyPlayer(source: allowed, sessions: nil)
        let other = SpotifyPlayer(source: denied, sessions: nil)

        await first.refresh()
        await other.refresh()
        first.pauseFromRow()
        other.pauseFromRow()
        XCTAssertEqual(first.permission, .allowed)
        XCTAssertEqual(other.permission, .denied)
        XCTAssertEqual(allowed.queries, 1)
        XCTAssertEqual(denied.queries, 0)
        XCTAssertEqual(allowed.sent, [.pause])
        XCTAssertTrue(denied.sent.isEmpty)
    }

    func testPlayingSongShowsTheRowOnlyWithRoom() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        let track = SpotifyTrack(title: "One More Time", artist: "Daft Punk")
        fake.reply = .playing(track)
        await player.refresh()

        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(player.label, "One More Time · Daft Punk")
        XCTAssertTrue(player.showsRow)
        XCTAssertFalse(player.pausedFromHere, "Playing, not paused from our row")
        XCTAssertEqual(fake.asked, [true], "The first look asks permission once")

        await player.refresh()
        XCTAssertEqual(fake.asked, [true], "Allowed since, so no second question")
        XCTAssertEqual(fake.queries, 2)

        let prefs = isolatedPreferences()
        prefs.showsPlayer = true
        prefs.showsSpotifyPlayer = true
        prefs.sidebar = true
        prefs.sideIcons = false
        prefs.iconsOpened = false
        XCTAssertTrue(player.shows(in: prefs))
        prefs.showsSpotifyPlayer = false
        XCTAssertFalse(player.shows(in: prefs), "The setting off")
        prefs.showsSpotifyPlayer = true
        prefs.showsPlayer = false
        XCTAssertFalse(player.shows(in: prefs), "What's playing in other tabs off")
        prefs.showsPlayer = true
        prefs.sidebar = false
        XCTAssertFalse(player.shows(in: prefs), "Tabs across the top")
        prefs.sidebar = true
        prefs.sideIcons = true
        XCTAssertFalse(player.shows(in: prefs), "Icons only")
    }

    func testLabelKeepsJustASongWithNoArtist() {
        XCTAssertEqual(SpotifyTrack(title: "Interlude", artist: "").label, "Interlude")
    }

    func testPauseAndPlayFromTheRow() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        fake.reply = .playing(SpotifyTrack(title: "Song", artist: "Artist"))
        await player.refresh()

        player.pauseFromRow()
        XCTAssertEqual(fake.sent, [.pause])
        XCTAssertEqual(player.state, .paused)
        XCTAssertTrue(player.pausedFromHere)
        XCTAssertTrue(player.showsRow, "Paused from the row: it stays with its play")
        XCTAssertEqual(player.label, "Song · Artist", "Still naming the song")

        player.playFromRow()
        XCTAssertEqual(fake.sent, [.pause, .play])
        XCTAssertFalse(player.pausedFromHere)
        XCTAssertEqual(player.state, .playing)
        XCTAssertTrue(player.showsRow)

        // The play didn't take at Spotify: the next look says paused and
        // the row goes, as a tab paused in its page does.
        fake.reply = .paused
        await player.refresh()
        XCTAssertEqual(player.state, .paused)
        XCTAssertFalse(player.showsRow)
    }

    func testAQueryInFlightBeforePauseDoesNotDropThePausedRow() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        let song = SpotifyTrack(title: "Song", artist: "Artist")
        fake.reply = .playing(song)
        await player.refresh()

        // A look at Spotify starts, then the pause button is pressed before
        // Spotify answers that look with the old playing state.
        fake.holdNextQuery = true
        let stale = Task { await player.refresh() }
        while fake.heldQuery == nil { await Task.yield() }
        player.pauseFromRow()
        fake.reply = .paused
        let held = fake.heldQuery
        fake.heldQuery = nil
        held?.resume(returning: .playing(song))
        await stale.value

        XCTAssertEqual(player.state, .paused, "The stale look is ignored")
        XCTAssertTrue(player.pausedFromHere)
        XCTAssertTrue(player.showsRow, "Paused from the row, the row and its badge stay")

        await player.refresh()
        XCTAssertEqual(player.state, .paused)
        XCTAssertTrue(player.pausedFromHere)
        XCTAssertTrue(player.showsRow)
    }

    func testPreviousNextAndPausePlaySendTheirCommands() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        // Nothing playing out of sight: no transport button sends anything.
        player.previousFromRow()
        player.nextFromRow()
        XCTAssertTrue(fake.sent.isEmpty)

        fake.reply = .playing(SpotifyTrack(title: "Song", artist: "Artist"))
        await player.refresh()
        player.previousFromRow()
        player.nextFromRow()
        player.pauseFromRow()
        // Skipping works while paused from the row too.
        player.nextFromRow()
        player.previousFromRow()
        player.playFromRow()
        XCTAssertEqual(fake.sent, [.previous, .next, .pause, .next, .previous, .play])
    }

    func testEachCommandNamesSpotifysOwnVerb() {
        for (command, verb) in [(SpotifyCommand.previous, "previous track"), (.pause, "pause"),
                                (.play, "play"), (.next, "next track")] {
            let script = SpotifyBridge.script(command)
            XCTAssertTrue(script.contains("tell application id \"com.spotify.client\" to \(verb)"), script)
        }
    }

    func testPausedOutsideHidesAndCloseStaysGoneUntilPlayback() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        fake.reply = .playing(SpotifyTrack(title: "First", artist: "Artist"))
        await player.refresh()
        XCTAssertTrue(player.showsRow)

        fake.reply = .paused
        await player.refresh()
        XCTAssertFalse(player.showsRow, "Paused in Spotify itself: nothing to show")

        fake.reply = .playing(SpotifyTrack(title: "First", artist: "Artist"))
        await player.refresh()
        player.pauseFromRow()
        player.close()
        XCTAssertFalse(player.showsRow)
        XCTAssertFalse(player.pausedFromHere)

        fake.reply = .paused
        await player.refresh()
        XCTAssertFalse(player.showsRow, "Closed while paused stays hidden while paused")

        fake.reply = .playing(SpotifyTrack(title: "Second", artist: "Band"))
        await player.refresh()
        XCTAssertTrue(player.showsRow, "Played again: back, naming the new song")
        XCTAssertEqual(player.label, "Second · Band")
    }

    func testCloseWhilePlayingHidesUntilTheNextSong() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        let first = SpotifyTrack(title: "First", artist: "Artist")
        fake.reply = .playing(first)
        await player.refresh()
        XCTAssertTrue(player.showsRow)

        player.close()
        XCTAssertFalse(player.showsRow, "Closed: the row goes, the music carries on")
        XCTAssertEqual(player.state, .playing, "Closing doesn't pause Spotify")

        fake.reply = .playing(first)
        await player.refresh()
        XCTAssertFalse(player.showsRow, "Same song playing: still closed")

        let second = SpotifyTrack(title: "Second", artist: "Artist")
        fake.reply = .playing(second)
        await player.refresh()
        XCTAssertTrue(player.showsRow, "Next song: the row is back")
        XCTAssertEqual(player.label, "Second · Artist")
    }

    func testClosingWhilePlayingSurvivesPauseAndResumeOfTheSameSong() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        let song = SpotifyTrack(title: "Song", artist: "Artist")
        fake.reply = .playing(song)
        await player.refresh()
        player.close()
        fake.reply = .paused
        await player.refresh()
        XCTAssertFalse(player.showsRow)
        fake.reply = .playing(song)
        await player.refresh()
        XCTAssertFalse(player.showsRow, "The same song stays closed until another starts")
    }

    func testTrackChangeWhilePlayingUpdatesTheLabel() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        fake.reply = .playing(SpotifyTrack(title: "First", artist: "Artist"))
        await player.refresh()
        fake.reply = .playing(SpotifyTrack(title: "Second", artist: "Artist"))
        await player.refresh()
        XCTAssertEqual(player.label, "Second · Artist")
    }

    func testDeniedPermissionSendsNoSpotifyEvents() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        fake.permissionReply = .denied
        await player.refresh()
        XCTAssertEqual(player.permission, .denied)
        XCTAssertEqual(fake.queries, 0, "Denied: never asks Spotify")
        XCTAssertFalse(player.showsRow)

        // Allowed later in System Settings, without turning the switch off and on.
        fake.permissionReply = .allowed
        fake.reply = .playing(SpotifyTrack(title: "Song", artist: "Artist"))
        await player.refresh()
        XCTAssertEqual(player.permission, .allowed)
        XCTAssertEqual(fake.queries, 1)
        XCTAssertTrue(player.showsRow)
        XCTAssertEqual(fake.asked, [true, false], "The later look checks without asking again")
    }

    func testDeniedBySpotifyHidesTheRow() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        fake.reply = .playing(SpotifyTrack(title: "Song", artist: "Artist"))
        await player.refresh()
        XCTAssertTrue(player.showsRow)

        fake.reply = .denied
        await player.refresh()
        XCTAssertEqual(player.permission, .denied)
        XCTAssertFalse(player.showsRow)
    }

    func testSpotifyNotRunningHidesTheRowAndNeverLaunchesIt() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        fake.reply = .playing(SpotifyTrack(title: "Song", artist: "Artist"))
        await player.refresh()
        XCTAssertTrue(player.showsRow)

        fake.pid = nil
        await player.refresh()
        XCTAssertEqual(player.state, .notRunning)
        XCTAssertFalse(player.showsRow)
        XCTAssertEqual(fake.queries, 1, "Not open: no script is run that would launch it")

        // No running app means the play/pause buttons have nothing to ask.
        player.pauseFromRow()
        XCTAssertTrue(fake.sent.isEmpty)
    }

    func testClickingTheRowBringsSpotifyForward() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        fake.reply = .playing(SpotifyTrack(title: "Song", artist: "Artist"))
        await player.refresh()
        player.activate()
        XCTAssertEqual(fake.activated, 1)
    }

    func testSlowSpotifyKeepsTheLastRow() async {
        let fake = FakeSpotify()
        let player = SpotifyPlayer(source: fake, sessions: nil)
        fake.reply = .playing(SpotifyTrack(title: "Song", artist: "Artist"))
        await player.refresh()
        fake.reply = .failed
        await player.refresh()
        XCTAssertTrue(player.showsRow, "A slow or busy look doesn't flicker the row away")
        XCTAssertEqual(player.label, "Song · Artist")
    }

    func testArtworkAddressesAreReadFromSpotifyAndKeptOnTheTrack() {
        XCTAssertEqual(SpotifyArtwork.url(from: "spotify:image:abc123")?.absoluteString,
                       "https://i.scdn.co/image/abc123")
        XCTAssertEqual(SpotifyArtwork.url(from: "https://i.scdn.co/image/def456")?.absoluteString,
                       "https://i.scdn.co/image/def456")
        XCTAssertNil(SpotifyArtwork.url(from: nil))
        XCTAssertNil(SpotifyArtwork.url(from: "   "))
        XCTAssertNil(SpotifyArtwork.url(from: "file:///etc/passwd"))
        XCTAssertNil(SpotifyArtwork.url(from: "http://i.scdn.co/image/abc123"))
        XCTAssertNil(SpotifyArtwork.url(from: "spotify:image:"))
        XCTAssertTrue(SpotifyBridge.queryScript.contains("artwork url"))
    }

    func testTrackCarriesItsArtwork() {
        let plain = SpotifyTrack(title: "Song", artist: "Artist")
        let withArt = SpotifyTrack(title: "Song", artist: "Artist", artworkURL: "https://i.scdn.co/image/abc")
        XCTAssertNotEqual(plain, withArt)
        XCTAssertNil(plain.artworkURL)
        XCTAssertEqual(withArt.artworkURL, "https://i.scdn.co/image/abc")
    }

    func testSpotifyRowStyleIsThinByDefaultFindableAndPersisted() throws {
        let row = try XCTUnwrap(SettingsIndex.item(SpotifyRowStyle.key))
        XCTAssertEqual(row.page, .appearance)
        XCTAssertEqual(row.group, "window")
        XCTAssertEqual(row.within, "window.column")
        XCTAssertEqual(row.kind, .wide)
        XCTAssertTrue(SettingsIndex.find("album art").contains { $0.id == SpotifyRowStyle.key })
        XCTAssertEqual(SettingsIndex.needs(row), "Only with titles in the sidebar")

        let prefs = isolatedPreferences()
        XCTAssertEqual(prefs.spotifyRowStyle, .thin, "Thin until chosen")
        XCTAssertNil(prefs.store.object(forKey: SpotifyRowStyle.key), "Nothing written just by reading it")
        prefs.sidebar = true
        prefs.sideIcons = false
        prefs.showsSpotifyPlayer = false
        XCTAssertFalse(SettingsIndex.applies(row, prefs))
        XCTAssertEqual(SettingsIndex.needs(row, prefs), "Turn on Spotify in the sidebar")
        prefs.showsSpotifyPlayer = true
        XCTAssertTrue(SettingsIndex.applies(row, prefs))
        prefs.sidebar = false
        XCTAssertFalse(SettingsIndex.applies(row, prefs))
        XCTAssertEqual(SettingsIndex.needs(row, prefs), "Only with titles in the sidebar")
        prefs.sidebar = true
        let thin = SpotifyRow.height(prefs: prefs)
        XCTAssertEqual(thin, prefs.sideRow)
        prefs.spotifyRowStyle = .artwork
        XCTAssertGreaterThan(SpotifyRow.height(prefs: prefs), thin)
        XCTAssertEqual(isolatedPreferences(store: prefs.store).spotifyRowStyle, .artwork)
        XCTAssertEqual(prefs.store.string(forKey: SpotifyRowStyle.key), "artwork")
    }

    func testSettingIsOffByDefaultFindableAndOnlyWithSidebarTitles() throws {
        let key = SpotifyPlayer.settingKey
        let row = try XCTUnwrap(SettingsIndex.item(key))
        XCTAssertEqual(row.page, .appearance)
        XCTAssertEqual(row.group, "window")
        XCTAssertTrue(row.advanced)
        XCTAssertEqual(row.within, "window.column")
        XCTAssertFalse(row.findOnly)
        XCTAssertTrue(SettingsIndex.find("spotify").contains { $0.id == key })

        let prefs = isolatedPreferences()
        XCTAssertFalse(prefs.showsSpotifyPlayer, "Off until turned on")
        XCTAssertNil(prefs.store.object(forKey: key), "Nothing written just by reading it")
        prefs.sidebar = false
        XCTAssertFalse(SettingsIndex.applies(row, prefs))
        XCTAssertEqual(SettingsIndex.needs(row), "Only with titles in the sidebar")
        prefs.sidebar = true
        prefs.sideIcons = false
        XCTAssertTrue(SettingsIndex.applies(row, prefs))

        prefs.showsSpotifyPlayer = true
        XCTAssertTrue(isolatedPreferences(store: prefs.store).showsSpotifyPlayer)
        XCTAssertEqual(prefs.store.object(forKey: key) as? Bool, true)
    }
}
