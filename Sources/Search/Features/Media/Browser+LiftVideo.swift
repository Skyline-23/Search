import AppKit
import Combine
import WebKit

extension Browser {
    /// Meet's mini window went back to its call (MeetPiPWindow.back): the
    /// call's tab in front, in its space, and Search forward, as Chrome's
    /// back-to-tab does from another app.
    func showCall(_ id: UUID) {
        guard let tab = (tabs + parkedTabs).first(where: { $0.id == id }) else { return }
        if let space = parked.first(where: { $0.value.tabs.contains { $0 === tab } })?.key {
            switchSpace(to: space)
        }
        guard tabs.contains(where: { $0 === tab }) else { return }
        select(tab, floatPrevious: false, taking: true)
        windows.show(self)
        guard !Store.testing else { return }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Everything but the video goes out of the way, and the page it lives in
    /// moves house — into a small window that stays above everything.
    /// `otherwise`: the other page of a pair, tried when this one has
    /// nothing playing.
    func lift(_ tab: Tab?, quietly: Bool, otherwise: Tab? = nil, spaceRequest: UUID? = nil) {
        // One floating video at a time: one still in Search's window from
        // before picture in picture was chosen stays the only one out.
        if prefs.floatStyle == .system {
            guard !floater.showing else { return }
            if quietly, hasPictureInPicture {
                if let spaceRequest { _ = spaceFloat.finish(spaceRequest) }
                return
            }
            return picture(tab, quietly: quietly, otherwise: otherwise, spaceRequest: spaceRequest)
        }
        // One scrolled past is out already, in picture in picture.
        if quietly, playback.scrolledOut {
            if let spaceRequest { _ = spaceFloat.finish(spaceRequest) }
            return
        }
        // A tab just put down with ⌘W has no page to lift a video out of, and
        // asking it would only build an empty view to ask.
        guard let tab, tab.isWeb, !tab.asleep, !floater.showing else {
            if let otherwise { lift(otherwise, quietly: quietly, spaceRequest: spaceRequest) }
            else if let spaceRequest { _ = spaceFloat.finish(spaceRequest) }
            return
        }
        // A video filling the screen stays in its own space, as in Safari.
        // Its page is lent to WebKit's full-screen window, and moving it out
        // into the floating one left that window up, empty and black, to
        // come back to.
        guard tab.web.fullscreenState == .notInFullscreen else {
            if let spaceRequest { _ = spaceFloat.finish(spaceRequest) }
            return
        }
        // On its own, only a video somebody watches (Isolate.real: heard,
        // big enough, longer than a loop, not a preview), from any site: a
        // hero background on a studio's home page plays muted, and stays.
        // Only streaming sites' did before, and players elsewhere (Video.js,
        // Plyr, a broadcaster's own) stayed behind (idea 1248). Nor from a
        // site you grounded in its site card. ⌘⇧P still lifts from anywhere.
        // And only with a video playing there, as the page says (see
        // MediaKeys.watch): leaving a paused one on YouTube took a picture
        // of the page and a look through it, 20 to 30 ms, for nothing.
        if quietly, tab.pageAddress?.host().map(tab.services.prefs.groundedSites.holds) == true
            || !(tab.playingVideo || tab.noisy) {
            if let otherwise { lift(otherwise, quietly: quietly, spaceRequest: spaceRequest) }
            else if let spaceRequest { _ = spaceFloat.finish(spaceRequest) }
            return
        }
        // A picture of the page as it is, asked for in the same breath as the
        // isolation and before it: the page's process answers in the order
        // it is asked, so the picture is of the page before anything moved.
        // Isolating only once the picture is back would be a tenth of a
        // second late, and a muted video, which WebKit stops when nobody can
        // see it, might no longer be playing. The whole of the picture
        // covers the tab when the video lands, until the page has settled
        // there.
        //
        // At no more than a million and a bit pixels, the size of the page in
        // points or less: WebKit paints a picture of a page on the processor,
        // and one of the whole page at a Retina screen's size took half a
        // second (YouTube, 1412×728 points: 480 ms; 110 ms at one pixel a
        // point). The video's frame is cut from it at about the little
        // window's size anyway, and the tab's picture is up for a moment.
        let shape = tab.web.bounds.size
        let fine = tab.web.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let most = (1_200_000 * shape.width / max(shape.height, 1)).squareRoot()
        let picture = WKSnapshotConfiguration()
        picture.afterScreenUpdates = false
        picture.snapshotWidth = NSNumber(value: Double(min(shape.width, most) / fine))
        var shot: NSImage??
        var found: Any??
        var alone: NSImage??
        // Going to another tab, the stage holds on to this page, unseen,
        // until it is in the little window or has nothing to float.
        let stage = tab.web.superview as? StageView
        stage?.keep(tab.web)
        let held = quietly ? holdPlayers(for: tab, otherwise: otherwise) : []
        func all() {
            guard let shot, let found, let alone else { return }
            if let dict = found as? [String: Any], dict["floating"] as? Bool == true {
                defer { releasePlayers(held) }
                lifted(tab, shot: shot, alone: alone, found: found, quietly: quietly, otherwise: otherwise, spaceRequest: spaceRequest)
                stage?.letGo(tab.web)
                return
            }
            let frames = Array(tab.mediaFrames.reversed())
            guard !frames.isEmpty else {
                defer { releasePlayers(held) }
                lifted(tab, shot: shot, alone: alone, found: found, quietly: quietly, otherwise: otherwise, spaceRequest: spaceRequest)
                stage?.letGo(tab.web)
                return
            }
            let attempt = SubframeLift(tab: tab, page: tab.web, shot: shot, stage: stage,
                                       held: held, quietly: quietly, otherwise: otherwise, spaceRequest: spaceRequest)
            liftSubframes(frames, attempt: attempt)
        }
        tab.web.takeSnapshot(with: picture) { image, _ in
            MainActor.assumeIsolated {
                shot = .some(image)
                all()
            }
        }
        tab.web.evaluateInSearch(quietly ? Isolate.quietly : Isolate.on) { answer in
            MainActor.assumeIsolated {
                found = .some(answer)
                all()
            }
        }
        // And one of the video alone, asked for in the same breath after the
        // isolation, for the little window's still. Cut from the first, the
        // still carried whatever the page draws over the video, which the
        // little window never shows: the player's controls and gradients,
        // its watermark, captions, a dialog. The window opened on them, and
        // they vanished as the still came off (#543). Painted with the rest
        // of the page hidden, this one costs little.
        tab.web.takeSnapshot(with: picture) { image, _ in
            MainActor.assumeIsolated {
                alone = .some(image)
                all()
            }
        }
    }

    private struct SubframeLift {
        weak var tab: Tab?
        let page: PageView
        let shot: NSImage?
        let stage: StageView?
        let held: [Tab.ID]
        let quietly: Bool
        let otherwise: Tab?
        let spaceRequest: UUID?
    }

    /// Rank candidate subframes by largest playing video area when more than
    /// one subframe has played media, then isolate the winning frame (#851).
    private func liftSubframes(_ frames: [WKFrameInfo], attempt: SubframeLift) {
        if frames.count <= 1 {
            trySubframes(frames, index: 0, attempt: attempt)
            return
        }
        let probe = Isolate.videoArea(quietly: attempt.quietly)
        var areas = Array(repeating: 0.0, count: frames.count)
        var remaining = frames.count
        for (i, frame) in frames.enumerated() {
            attempt.page.evaluateInSearch(probe, in: frame) { [weak self] result in
                MainActor.assumeIsolated {
                    areas[i] = (result as? NSNumber)?.doubleValue ?? 0
                    remaining -= 1
                    guard remaining == 0 else { return }
                    guard let self else {
                        attempt.stage?.letGo(attempt.page)
                        return
                    }
                    let ranked = frames.indices
                        .sorted { areas[$0] > areas[$1] }
                        .map { frames[$0] }
                    self.trySubframes(ranked, index: 0, attempt: attempt)
                }
            }
        }
    }

    /// Try embedded frames in order (e.g. Google Drive's youtube.googleapis.com
    /// player, #851) when the main frame has no video.
    private func trySubframes(_ frames: [WKFrameInfo], index: Int, attempt: SubframeLift) {
        func finish() {
            releasePlayers(attempt.held)
            attempt.stage?.letGo(attempt.page)
        }
        guard let tab = attempt.tab else {
            finish()
            if let spaceRequest = attempt.spaceRequest { _ = spaceFloat.finish(spaceRequest) }
            return
        }
        guard index < frames.count else {
            finish()
            lifted(tab, shot: attempt.shot, alone: nil, found: nil,
                   quietly: attempt.quietly, otherwise: attempt.otherwise, spaceRequest: attempt.spaceRequest)
            return
        }
        let frame = frames[index]
        attempt.page.evaluateInSearch(attempt.quietly ? Isolate.quietly : Isolate.on, in: frame) { [weak self] answer in
            MainActor.assumeIsolated {
                guard let self else {
                    attempt.stage?.letGo(attempt.page)
                    return
                }
                guard let tab = attempt.tab else {
                    finish()
                    if let spaceRequest = attempt.spaceRequest { _ = self.spaceFloat.finish(spaceRequest) }
                    return
                }
                guard let dict = answer as? [String: Any], dict["floating"] as? Bool == true else {
                    self.trySubframes(frames, index: index + 1, attempt: attempt)
                    return
                }
                let frameURL = frame.request.url?.absoluteString ?? ""
                attempt.page.evaluateInSearch(Isolate.frameOn(url: frameURL)) { [weak self] hostAnswer in
                    MainActor.assumeIsolated {
                        guard let self else {
                            attempt.stage?.letGo(attempt.page)
                            return
                        }
                        guard let tab = attempt.tab else {
                            attempt.page.evaluateInSearch(Isolate.off, in: frame)
                            attempt.page.evaluateInSearch(Isolate.off)
                            finish()
                            if let spaceRequest = attempt.spaceRequest { _ = self.spaceFloat.finish(spaceRequest) }
                            return
                        }
                        guard let host = hostAnswer as? [String: Any], host["floating"] as? Bool == true else {
                            attempt.page.evaluateInSearch(Isolate.off, in: frame)
                            self.trySubframes(frames, index: index + 1, attempt: attempt)
                            return
                        }
                        finish()
                        self.lifted(tab, shot: attempt.shot, alone: nil, found: host, frame: frame,
                                    quietly: attempt.quietly, otherwise: attempt.otherwise, spaceRequest: attempt.spaceRequest)
                    }
                }
            }
        }
    }

    /// The page isolated, or not, and pictured as it was before: into the
    /// little window, or on to the other page of a pair.
    private func lifted(_ tab: Tab, shot: NSImage?, alone: NSImage?, found answer: Any?, frame: WKFrameInfo? = nil, quietly: Bool, otherwise: Tab?, spaceRequest: UUID? = nil) {
        guard let found = answer as? [String: Any], found["floating"] as? Bool == true else {
            if let otherwise { return lift(otherwise, quietly: quietly, spaceRequest: spaceRequest) }
            if let spaceRequest { _ = spaceFloat.finish(spaceRequest) }
            if !quietly { announce("Nothing is playing here") }
            return
        }
        if quietly, tab.pageAddress?.host().map(tab.services.prefs.groundedSites.holds) == true {
            if let frame { tab.built?.evaluateInSearch(Isolate.off, in: frame) }
            tab.built?.evaluateInSearch(Isolate.off)
            if let otherwise { return lift(otherwise, quietly: quietly, spaceRequest: spaceRequest) }
            if let spaceRequest { _ = spaceFloat.finish(spaceRequest) }
            return
        }
        guard finishSpaceFloat(spaceRequest, tab: tab, system: false, frame: frame) else { return }
        // Out again before it had settled in its tab: the page isn't as it
        // was left yet, and the picture from the first time still is.
        var left = shot
        if playback.landed?.tab == tab.id {
            left = playback.landed?.picture
            playback.landing.end()
        }
        playback.leftAs = left.map { (tab.id, $0) }
        floating = tab.id
        playback.floatingFrame = frame
        tab.floating = true
        ownFloater()
        let still = alone.flatMap { alone in
            Float.still(
                of: alone,
                picture: (found["alone"] as? [NSNumber] ?? []).map(\.doubleValue),
                page: (found["page"] as? [NSNumber] ?? []).map(\.doubleValue)
            )
        }
        floater.lift(tab.web, still: still)
    }

    /// Back into its tab. The stage takes the page again on its next layout,
    /// which is what the self-healing there is for.
    ///
    /// The tab shows the page as it was left until the page is that again
    /// (see Isolate.off). Put back as it comes, it showed the video alone at
    /// the little window's size, then the page around it, then the video
    /// growing into its place. `covering`: false for a tab on its way out,
    /// with nobody to see it land.
    func land(covering: Bool = true) {
        // Another window's video: that window takes it back.
        if floating == nil, let owner = windows.all.first(where: { $0 !== self && $0.floating != nil }) {
            return owner.land(covering: covering)
        }
        // The window closes whatever else is true. Tying that to the bookkeeping
        // is how a little window outlives the thing that opened it.
        if floater.showing { floater.drop() }
        let left = playback.leftAs
        playback.leftAs = nil
        let frame = playback.floatingFrame
        playback.floatingFrame = nil
        guard let id = floating, let tab = (tabs + parkedTabs).first(where: { $0.id == id }) else { return }
        floating = nil
        // One landing at a time: one still settling elsewhere is uncovered now.
        playback.landing.end()
        if covering, let left, left.tab == id {
            tab.cover(with: left.picture)
            playback.landed = left
        }
        tab.floating = false
        if let frame { tab.web.evaluateInSearch(Isolate.off, in: frame) }
        tab.web.evaluateInSearch(Isolate.off)
        guard playback.landed != nil else { return }
        playback.landingReceipt = playback.landing.watch(tab.web, within: 1.5).sink { [weak self, weak tab] in
            guard let self, let landed = self.playback.landed else { return }
            self.playback.landed = nil
            tab?.uncover(landed.picture)
        }
    }
}
