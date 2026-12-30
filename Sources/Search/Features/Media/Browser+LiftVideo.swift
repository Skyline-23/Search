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
        let handoff = VideoHandoff(in: self, from: tab, quietly: quietly, otherwise: otherwise, spaceRequest: spaceRequest)
        let request = VideoLift(handoff: handoff, quietly: quietly)
        pageReads.observe(request.capture(picture)) { result in
            result.handleEvents(receiveCancel: { request.cancel() }).sink { [weak self] value in
                guard let self, let tab = handoff.current else { return request.cancel() }
                defer { handoff.finish() }
                self.lifted(tab, capture: value, quietly: quietly, otherwise: otherwise, spaceRequest: spaceRequest)
            }
        }
    }

    /// The page isolated, or not, and pictured as it was before: into the
    /// little window, or on to the other page of a pair.
    private func lifted(_ tab: Tab, capture: VideoLift.Capture, quietly: Bool, otherwise: Tab?, spaceRequest: UUID?) {
        guard let source = capture.source else {
            if let otherwise { return lift(otherwise, quietly: quietly, spaceRequest: spaceRequest) }
            if let spaceRequest { _ = spaceFloat.finish(spaceRequest) }
            if !quietly { announce("Nothing is playing here") }
            return
        }
        let frame = source.frame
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
        var left = capture.page
        if playback.landed?.tab == tab.id {
            left = playback.landed?.picture
            playback.landing.end()
        }
        playback.leftAs = left.map { (tab.id, $0) }
        floating = tab.id
        playback.floatingFrame = frame
        tab.floating = true
        ownFloater()
        let still = capture.isolated.flatMap { alone in
            Float.still(
                of: alone,
                picture: (source.details["alone"] as? [NSNumber] ?? []).map(\.doubleValue),
                page: (source.details["page"] as? [NSNumber] ?? []).map(\.doubleValue)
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
