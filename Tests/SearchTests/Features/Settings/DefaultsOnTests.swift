import AppKit
import Combine
import XCTest
@testable import Search

/// The switches on for everyone who never touched them (Drice, 25 Nov 2026):
/// on with no line in the settings, off with a line saying off, and the
/// reads outside Preferences agreeing. Most have no switch since 27 Nov
/// 2026 (Retired): their line is still read, as a choice made before.
@MainActor
final class DefaultsOnTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    static let keys = ["privacy.httpsFirst", "tabs.undoReopens", "video.keys", "tabs.popupWindows", "tabs.frontBeside",
                       "tabs.swipeBackCloses", "reader.follows", "pages.capture", "sites.styles",
                       "home.grid", Motion.lightKey, "float.minimize", "pins.folders", "commandbar",
                       "sidebar.player", "tabs.pinCounts", "tabs.newAfterLast", "menu.goToSelection"]
    /// Still off unless turned on.
    /// "wheel.smooth" was on from 25 Nov 2026 until 27 Nov: off again, it
    /// cost about four times the CPU per notch.
    static let offKeys = ["fold.loadingLine", "search.suggest", "pages.bounce", "passwords.fill.prove", "tabs.lazy", "links.little.tabs", "tabs.closeAfterApp", "float.scrolled", "wheel.smooth"]

    private func stylesEnabled(for prefs: Preferences) -> Bool {
        let styles = SiteStyles(file: TestWorld.home.appendingPathComponent(UUID().uuidString), fonts: SiteFonts(catalog: TestFonts()))
        let subscription = styles.follow(prefs)
        defer { subscription.cancel() }
        return styles.on
    }

    /// Observe what this instance sends to its adapters, without changing
    /// the global WebKit defaults or the UI of another test.
    private func load(_ store: UserDefaults, environment input: PreferenceEnvironment? = nil) -> Preferences {
        let environment = input ?? .isolated
        var glide: Bool?
        let effects = environment.effects.sink { effect in
            switch effect {
            case .wheelGlide(let value): glide = value
            default: break
            }
        }
        let prefs = isolatedPreferences(store: store, environment: environment)
        effects.cancel()
        XCTAssertEqual(prefs.triesHTTPSFirst, store.object(forKey: "privacy.httpsFirst") as? Bool ?? true)
        XCTAssertEqual(DocumentOptions(prefs).videoKeys, prefs.videoKeys)
        let player = Search.Float(settings: store, motion: prefs.motion, flicks: prefs.$floatFlicks, minimizes: prefs.$floatMinimizes)
        XCTAssertEqual(player.minimizes, prefs.floatMinimizes)
        XCTAssertEqual(player.flicks, prefs.floatFlicks)
        XCTAssertEqual(glide, prefs.wheelGlides)
        return prefs
    }

    private func read(_ prefs: Preferences) -> [String: Bool] {
        ["privacy.httpsFirst": prefs.triesHTTPSFirst,
         "tabs.undoReopens": prefs.undoReopensTab,
         "video.keys": prefs.videoKeys,
         "tabs.popupWindows": prefs.popupWindows,
         "tabs.frontBeside": prefs.frontLinksBeside,
         "tabs.swipeBackCloses": prefs.swipeBackCloses,
         "reader.follows": prefs.readerFollowsLook,
         "pages.capture": prefs.capturesPages,
         "sites.styles": prefs.sitesStyles && stylesEnabled(for: prefs),
         "home.grid": prefs.homeGrid,
         Motion.lightKey: prefs.lightMotion,
         "float.minimize": prefs.floatMinimizes,
         "pins.folders": prefs.pinFolders,
         "commandbar": prefs.commandBar,
         "sidebar.player": prefs.showsPlayer,
         "tabs.pinCounts": prefs.showsPinCounts,
         "tabs.newAfterLast": prefs.newTabAfterLast,
         "menu.goToSelection": prefs.goToSelection]
    }

    func testOnWithNoLineOffWithALineSayingOff() {
        let store = isolatedSettings()
        let fresh = load(store)
        XCTAssertEqual(read(fresh), Dictionary(uniqueKeysWithValues: Self.keys.map { ($0, true) }))
        XCTAssertFalse(fresh.engineSuggests)
        XCTAssertFalse(fresh.bounces)
        XCTAssertFalse(fresh.asksBeforeFilling)
        XCTAssertFalse(fresh.lazyTabs)
        XCTAssertFalse(fresh.showsLoadingLine, "the loading line is off unless turned on")
        XCTAssertFalse(fresh.linksFindTabs)
        XCTAssertFalse(fresh.closesLeftoverTabs, "a tab stays after its link opens an app unless turned on")
        XCTAssertFalse(fresh.wheelGlides, "smooth wheel off unless turned on")
        XCTAssertNil(store.object(forKey: "wheel.smooth"), "nothing written for the default")
        // Read where they are used, outside Preferences, the same way.
        XCTAssertEqual(fresh.idleWait(lowPower: true), 600, "Save power in Low Power Mode, on")
        store.set("dark", forKey: "reader.look")
        XCTAssertEqual(fresh.readerLook, .dark, "reading mode follows the look chosen")
        store.removeObject(forKey: "reader.look")
        // Nothing is written for a default.
        XCTAssertTrue(Self.keys.allSatisfy { store.object(forKey: $0) == nil })

        Self.keys.forEach { store.set(false, forKey: $0) }
        let off = load(store)
        XCTAssertEqual(read(off), Dictionary(uniqueKeysWithValues: Self.keys.map { ($0, false) }))
        XCTAssertEqual(off.idleWait(lowPower: true), 1800, "turned off, it stays off")
        XCTAssertEqual(off.readerLook, .light, "turned off, the article is light")

        // Turned on by hand (while it was on for everyone, or since): it stays on.
        store.set(true, forKey: "wheel.smooth")
        let chosen = load(store)
        XCTAssertTrue(chosen.wheelGlides, "smooth wheel turned on stays on")
    }

    /// Settings cut in half (27 Nov 2026): the switches it took out are
    /// built in. Seen with lines not read (a fresh settings domain), whatever an
    /// earlier build left: what someone who never touched them gets. Since
    /// 28 Nov 2026 a line is read for everyone (testEarlierChoicesStand).
    static let retiredOn = ["tabs.undoReopens", "video.keys", "tabs.popupWindows", "tabs.frontBeside", "tabs.swipeBackCloses",
                            "reader.follows", "pages.capture", "sites.styles", "home.grid", Motion.lightKey, "float.minimize",
                            "pins.folders", "commandbar", "sidebar.player", "tabs.pinCounts", "tabs.newAfterLast",
                            "meet.pip", "pins.preview", "swipe.history", UpdateNotice.key, "pins.home", "pins.peek",
                            // Off until 27 Nov 2026, on for everyone since.
                            "newtab.recent"]
    static let retiredOff = ["tabs.reading", "tabs.give", "reader.twins", "field.hidesPage", "tabs.clickAddressOnly"]

    /// Back in Settings since 24 Dec 2026: off for a new Search, a line left
    /// from before its switch went away stands, and it is no longer listed
    /// among the earlier choices.
    func testBounceIsASwitchAgain() {
        let app = isolatedWindows()
        let prefs = app.preferences
        XCTAssertFalse(prefs.bounces || app.pageServices.swipe.bounces)
        prefs.bounces = true
        XCTAssertTrue(app.pageServices.swipe.bounces, "at once")
        XCTAssertEqual(prefs.store.object(forKey: "pages.bounce") as? Bool, true)
        let again = Preferences(store: prefs.store, environment: .isolated)
        XCTAssertTrue(again.bounces && SwipeSettings(again).bounces, "after a relaunch, or a line from before")
        XCTAssertFalse(Retired.earlier(prefs.store).contains { $0.key == "pages.bounce" })
    }

    func testRetiredSwitchesAreFixedWhateverTheLineSays() {
        let store = isolatedSettings()
        let all = Self.retiredOn + Self.retiredOff
        var environment = PreferenceEnvironment.isolated
        environment.readsEarlierChoices = false

        func check(_ prefs: Preferences, _ said: String) {
            XCTAssertTrue(prefs.undoReopensTab && prefs.videoKeys && prefs.popupWindows
                          && prefs.frontLinksBeside && prefs.swipeBackCloses && prefs.readerFollowsLook, said)
            XCTAssertTrue(prefs.capturesPages && prefs.sitesStyles && stylesEnabled(for: prefs) && prefs.homeGrid, said)
            XCTAssertTrue(prefs.lightMotion && prefs.floatMinimizes && prefs.pinFolders, said)
            XCTAssertTrue(prefs.commandBar && prefs.showsPlayer && prefs.showsPinCounts && prefs.newTabAfterLast, said)
            XCTAssertTrue(prefs.meetPiP && prefs.meetPolicy.enabled && prefs.pinPreviews && prefs.holdsHistory && SwipeSettings(prefs).holdsHistory, said)
            XCTAssertTrue(prefs.showsUpdateReady && prefs.pinsKeepSite && prefs.pinsGoHome && prefs.pinsPeek, said)
            XCTAssertTrue(prefs.recentInNewTab, said)
            XCTAssertFalse(prefs.showsReading || prefs.tabsGive || prefs.readsTwins || prefs.fieldHidesPage
                           || prefs.tabClickAddressOnly, said)
            XCTAssertEqual(prefs.idleWait(lowPower: true), 600, said)
            store.set("dark", forKey: "reader.look")
            XCTAssertEqual(prefs.readerLook, .dark, said)
            store.removeObject(forKey: "reader.look")
        }

        all.forEach(store.removeObject(forKey:))
        check(load(store, environment: environment), "no line")
        XCTAssertTrue(load(store, environment: environment).earlierChoices.isEmpty, "no group while lines aren't read")
        XCTAssertTrue(all.allSatisfy { store.object(forKey: $0) == nil }, "nothing written for a fixed switch")

        // A line the other way, not read here: left where it is.
        Self.retiredOn.forEach { store.set(false, forKey: $0) }
        Self.retiredOff.forEach { store.set(true, forKey: $0) }
        let prefs = load(store, environment: environment)
        let optedOut = load(store)
        XCTAssertFalse(optedOut.undoReopensTab)
        XCTAssertFalse(optedOut.earlierChoices.isEmpty)
        check(prefs, "an old line the other way")
        prefs.reread()
        check(prefs, "read again from the file")
        XCTAssertTrue(Self.retiredOn.allSatisfy { store.object(forKey: $0) as? Bool == false }, "old lines left alone")
        XCTAssertTrue(Self.retiredOff.allSatisfy { store.object(forKey: $0) as? Bool == true }, "old lines left alone")
    }

    func testInlinePredictionsFollowTheMacUntilChosen() {
        let store = isolatedSettings()
        let webKitDomain = "predictions-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: webKitDomain)!
        defer { defaults.removePersistentDomain(forName: webKitDomain) }
        func reload(followsSystem: Bool) -> Preferences {
            var environment = PreferenceEnvironment.isolated
            environment.inlinePredictions = { followsSystem }
            environment.delivery = environment.effects.sink { effect in
                if case .predictions(let value) = effect {
                    Preferences.tellWebKit(inlinePredictions: value, in: defaults)
                }
            }
            return isolatedPreferences(store: store, environment: environment)
        }
        // An earlier build's false, written with no choice made, goes.
        defaults.set(false, forKey: Preferences.inlinePredictionsKey)
        XCTAssertTrue(reload(followsSystem: true).inlinePredictions)
        XCTAssertFalse(reload(followsSystem: false).inlinePredictions)
        XCTAssertNil(defaults.persistentDomain(forName: webKitDomain)?[Preferences.inlinePredictionsKey])
        XCTAssertNil(store.object(forKey: "inlinePredictions"))

        store.set(false, forKey: "inlinePredictions")
        XCTAssertFalse(reload(followsSystem: true).inlinePredictions)
        XCTAssertEqual(defaults.persistentDomain(forName: webKitDomain)?[Preferences.inlinePredictionsKey] as? Bool, false)
    }

    /// Every retired switch has its row in Your earlier choices, under the
    /// value built in for it, and a property it sets.
    func testEveryRetiredSwitchIsListed() {
        let lines = Set(Retired.switches.flatMap { $0.key == "pins.keep" ? ["pins.home", "pins.peek"] : [$0.key] })
        XCTAssertEqual(lines, Set(Self.retiredOn + Self.retiredOff))
        XCTAssertEqual(Set(Retired.switches.filter { !$0.builtIn }.map(\.key)), Set(Self.retiredOff))
        XCTAssertEqual(Retired.switches.count, Set(Retired.switches.map(\.key)).count, "one row each")
        let prefs = isolatedPreferences()
        for item in Retired.switches {
            prefs.setRetired(item.key, !item.builtIn)
            XCTAssertEqual(prefs.retired(item.key), !item.builtIn, item.key)
            prefs.setRetired(item.key, item.builtIn)
            XCTAssertEqual(prefs.retired(item.key), item.builtIn, item.key)
        }
    }

    /// 28 Nov 2026 (Drice's "Show counts on pins", off long before, came
    /// back on with the cut): a line someone left on a retired switch is
    /// their choice and stands; no line is what is built in; Your earlier
    /// choices lists only the switches set the other way, and putting one
    /// back to what is built in takes its line away.
    func testEarlierChoicesStand() {
        let store = isolatedSettings()
        let all = Self.retiredOn + Self.retiredOff
        let fresh = load(store)
        XCTAssertTrue(fresh.showsPinCounts && fresh.undoReopensTab && fresh.pinsKeepSite && fresh.meetPiP && fresh.meetPolicy.enabled)
        XCTAssertFalse(fresh.showsReading || fresh.tabsGive)
        XCTAssertTrue(Retired.earlier(store).isEmpty, "never touched: no group")
        XCTAssertTrue(all.allSatisfy { store.object(forKey: $0) == nil }, "nothing written")

        // Lines saying what is built in: nothing to list.
        Self.retiredOn.forEach { store.set(true, forKey: $0) }
        Self.retiredOff.forEach { store.set(false, forKey: $0) }
        XCTAssertTrue(Retired.earlier(store).isEmpty, "a line that agrees is no earlier choice")

        // The case Drice met, alone.
        all.forEach(store.removeObject(forKey:))
        store.set(false, forKey: "tabs.pinCounts")
        store.set(true, forKey: "tabs.give")
        var prefs = load(store)
        XCTAssertFalse(prefs.showsPinCounts, "pin counts turned off stay off")
        XCTAssertTrue(prefs.tabsGive, "tabs that give, turned on, stay on")
        XCTAssertTrue(prefs.undoReopensTab, "the rest as built in")
        XCTAssertEqual(Retired.earlier(store).map(\.key), ["tabs.pinCounts", "tabs.give"])
        XCTAssertEqual(Retired.earlier(store).first?.title, "Show counts on pins")
        prefs.reread()
        XCTAssertFalse(prefs.showsPinCounts, "read again, still off")

        // Turned back on from the group: built in again, the line gone.
        prefs.setRetired("tabs.pinCounts", true)
        XCTAssertTrue(prefs.showsPinCounts)
        XCTAssertNil(store.object(forKey: "tabs.pinCounts"))
        XCTAssertEqual(Retired.earlier(store).map(\.key), ["tabs.give"])
        // Flipped the other way again from the group: a choice once more.
        prefs.setRetired("tabs.pinCounts", false)
        XCTAssertEqual(store.object(forKey: "tabs.pinCounts") as? Bool, false)

        // Every switch set the other way: each followed, each listed.
        Self.retiredOn.forEach { store.set(false, forKey: $0) }
        Self.retiredOff.forEach { store.set(true, forKey: $0) }
        prefs = load(store)
        XCTAssertFalse(prefs.undoReopensTab || prefs.videoKeys || prefs.popupWindows
                       || prefs.frontLinksBeside || prefs.swipeBackCloses || prefs.readerFollowsLook)
        XCTAssertFalse(prefs.capturesPages || prefs.sitesStyles || stylesEnabled(for: prefs) || prefs.homeGrid)
        XCTAssertFalse(prefs.lightMotion || prefs.floatMinimizes || prefs.pinFolders)
        XCTAssertFalse(prefs.commandBar || prefs.showsPlayer || prefs.showsPinCounts || prefs.newTabAfterLast)
        XCTAssertFalse(prefs.meetPiP || prefs.meetPolicy.enabled || prefs.pinPreviews || prefs.holdsHistory || SwipeSettings(prefs).holdsHistory)
        XCTAssertFalse(prefs.showsUpdateReady || prefs.pinsKeepSite || prefs.recentInNewTab)
        XCTAssertTrue(prefs.showsReading && prefs.tabsGive && prefs.readsTwins && prefs.fieldHidesPage
                      && prefs.tabClickAddressOnly)
        XCTAssertEqual(prefs.idleWait(lowPower: true), 1800, "Low Power motion turned off stays off")
        store.set("dark", forKey: "reader.look")
        XCTAssertEqual(prefs.readerLook, .light, "reading mode that didn't follow the look still doesn't")
        store.removeObject(forKey: "reader.look")
        XCTAssertEqual(Set(Retired.earlier(store).map(\.key)), Set(Retired.switches.map(\.key)))

        // Pins keep their site: one of its two lines turned off is off.
        all.forEach(store.removeObject(forKey:))
        store.set(false, forKey: "pins.home")
        XCTAssertFalse(load(store).pinsKeepSite)
        XCTAssertEqual(Retired.earlier(store).map(\.key), ["pins.keep"])
        store.set(true, forKey: "pins.peek")
        XCTAssertTrue(load(store).pinsKeepSite, "either on is on")
        XCTAssertTrue(Retired.earlier(store).isEmpty)
    }

    /// Another Mac's line on a retired switch is never taken outside a test
    /// world: a Mac that never had it keeps what is built in, and a choice
    /// made here isn't overwritten.
    func testRetiredLinesDontComeFromAnotherMac() {
        let store = isolatedSettings()
        let environment = PreferenceEnvironment.isolated(in: TestWorld.home, testing: false)
        let prefs = isolatedPreferences(store: store, environment: environment)
        let peer = isolatedPreferences()
        // Keep both policies alive at once. Neither may configure the other.
        XCTAssertFalse(prefs.acceptsRetiredSync)
        XCTAssertTrue(peer.acceptsRetiredSync)
        SyncSettings.apply(["set:pins.home": "false"], to: peer)
        XCTAssertFalse(peer.pinsGoHome)
        SyncSettings.apply(["set:pins.home": "false"], to: prefs)
        XCTAssertTrue(prefs.pinsGoHome, "another Mac's off isn't taken")
        XCTAssertNil(store.object(forKey: "pins.home"), "and nothing is written")
        store.set(false, forKey: "pins.home")
        let chose = isolatedPreferences(store: store, environment: environment)
        SyncSettings.apply(["set:pins.home": "true"], to: chose)
        XCTAssertFalse(chose.pinsGoHome, "a choice made here stands")
        XCTAssertEqual(store.object(forKey: "pins.home") as? Bool, false)
    }

    func testWheelGlideSpringIsMonotonicConservesDistanceAndClampsFrameDrops() {
        var spring = WheelGlide.Spring()
        spring.add(CGVector(dx: 0, dy: -WheelGlide.line))
        var deltas: [CGFloat] = []
        var settled = false
        for _ in 0..<120 {
            let result = spring.step(dt: 1.0 / 120)
            deltas.append(result.delta.dy)
            if result.settled {
                settled = true
                break
            }
        }
        XCTAssertTrue(settled, "Single notch settles cleanly")
        XCTAssertEqual(deltas.reduce(0, +), -WheelGlide.line, "Exact pixel distance conserved")
        XCTAssertTrue(deltas.allSatisfy { $0 <= 0 }, "No overshoot or reverse step")
        // Smooth ramp-in: first 120 Hz frame does not spike higher than the peak frame.
        let peak = deltas.map { abs($0) }.max() ?? 0
        XCTAssertLessThan(abs(deltas.first ?? 0), peak, "Spring ramps in smoothly instead of spiking on frame 1")

        // A heavy-page main-thread stall (e.g. 150 ms) is clamped to maxFrame so it cannot jump.
        var stalled = WheelGlide.Spring()
        stalled.add(CGVector(dx: 0, dy: -WheelGlide.line * 3))
        let firstJump = stalled.step(dt: 0.15)
        XCTAssertFalse(firstJump.settled)
        XCTAssertLessThan(abs(firstJump.delta.dy), WheelGlide.line, "Frame-drop clamp prevents huge jumps on stalled frames")

        // Chaining notches mid-glide conserves total distance; reversing direction drops leftover momentum.
        var chained = WheelGlide.Spring()
        chained.add(CGVector(dx: 0, dy: -WheelGlide.line))
        for _ in 0..<6 { _ = chained.step(dt: 1.0 / 120) }
        chained.add(CGVector(dx: 0, dy: -WheelGlide.line))
        var total = chained.done.dy
        for _ in 0..<160 {
            let r = chained.step(dt: 1.0 / 120)
            total += r.delta.dy
            if r.settled { break }
        }
        XCTAssertEqual(total, -WheelGlide.line * 2, "Chained notches conserve full distance")

        var reversed = WheelGlide.Spring()
        reversed.add(CGVector(dx: 0, dy: -WheelGlide.line * 2))
        for _ in 0..<4 { _ = reversed.step(dt: 1.0 / 120) }
        let atTurn = reversed.moved.dy
        reversed.add(CGVector(dx: 0, dy: WheelGlide.line))
        XCTAssertEqual(reversed.velocity.dy, 0, "Reversing scroll direction resets momentum immediately")
        XCTAssertEqual(reversed.target.dy, atTurn + WheelGlide.line, accuracy: 0.001)
    }
}
