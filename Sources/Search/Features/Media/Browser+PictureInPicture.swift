import AppKit
import Combine
import WebKit

extension Browser {
    /// ⌘⇧P, for lifting one out by hand.
    func toggleFloat() {
        if toLittle("view.float") { return }
        guard spaceFloat.pending == nil else { return }
        if floater.showing {
            land()
            return
        }
        // One scrolled past is in picture in picture whichever is chosen.
        if playback.scrolledOut, let tab = [active, otherPane].compactMap({ $0 }).first(where: { $0.id == pictured }) {
            unpicture(tab)
            tab.built?.evaluateInSearch(ScrolledPast.toVideo)
            return
        }
        if prefs.floatStyle == .system {
            picture(active, quietly: false, toggle: true, otherwise: otherPane)
            return
        }
        lift(active, quietly: false, otherwise: otherPane)
    }

    /// The page in `tab` was scrolled past its playing video, or back to it
    /// (ScrolledPast.swift). macOS has one picture in picture: another video
    /// already out stays the one.
    func scrolled(_ tab: Tab, past: Bool) {
        if Store.testing { return playback.scrollObservations.append(past) }
        guard past else {
            if pictured == tab.id, playback.scrolledOut { unpicture(tab) }
            return
        }
        guard prefs.floatsScrolled, !floater.showing, spaceFloat.pending == nil,
              window?.occlusionState.contains(.visible) == true, !Self.windowAway(window),
              !windows.all.contains(where: { $0.hasPictureInPicture }) else { return }
        picture(tab, quietly: true, scrolled: true)
    }

    /// The video playing in `tab` into picture in picture (NativePiP).
    /// `toggle`: ⇧⌘P, which also brings one back.
    func picture(_ tab: Tab?, quietly: Bool, toggle: Bool = false, otherwise: Tab? = nil, spaceRequest: UUID? = nil,
                         scrolled: Bool = false) {
        guard let tab, !tab.isBlank, !tab.asleep, tab.web.fullscreenState == .notInFullscreen else {
            if let otherwise { picture(otherwise, quietly: quietly, toggle: toggle, spaceRequest: spaceRequest) }
            else if let spaceRequest { _ = spaceFloat.finish(spaceRequest) }
            return
        }
        if quietly, tab.pageAddress?.host().map(tab.services.prefs.groundedSites.holds) == true {
            if let otherwise { picture(otherwise, quietly: quietly, toggle: toggle, spaceRequest: spaceRequest) }
            else if let spaceRequest { _ = spaceFloat.finish(spaceRequest) }
            return
        }
        let handoff = VideoHandoff(in: self, from: tab, quietly: quietly, otherwise: otherwise, spaceRequest: spaceRequest)
        var candidates: [WKFrameInfo?] = []
        if toggle, pictured == tab.id, let activeFrame = playback.picturedFrame {
            candidates.append(activeFrame)
        }
        candidates.append(nil)
        candidates.append(contentsOf: tab.mediaFrames.reversed().map { Optional($0) })
        let script = NativePiP.script(toggle: toggle, scrolled: scrolled)
        let selection = NativePiP.select(for: handoff, frames: candidates, script: script)
        pageReads.observe(selection) { result in
            result.handleEvents(receiveCancel: { handoff.cancel() }).sink { [weak self] answer in
                guard let self, let tab = handoff.current else { return handoff.cancel() }
                switch answer {
                case .entered(let frame):
                    if quietly, tab.pageAddress?.host().map(tab.services.prefs.groundedSites.holds) == true {
                        handoff.page.evaluateInSearch(NativePiP.off, in: frame)
                        handoff.finish()
                        if let otherwise { return self.picture(otherwise, quietly: quietly, toggle: toggle, spaceRequest: spaceRequest) }
                        if let spaceRequest { _ = self.spaceFloat.finish(spaceRequest) }
                        return
                    }
                    if self.finishSpaceFloat(spaceRequest, tab: tab, system: true, frame: frame) {
                        self.pictured = tab.id
                        self.playback.picturedFrame = frame
                        self.playback.scrolledOut = scrolled
                        tab.expectPictureInPicture()
                    }
                    handoff.finish()
                case .exited:
                    if self.pictured == tab.id { self.pictured = nil }
                    handoff.cancel()
                case .refused:
                    handoff.cancel()
                    if !quietly { self.announce("This page keeps its video to itself") }
                case .absent:
                    handoff.finish()
                    if let otherwise { return self.picture(otherwise, quietly: quietly, toggle: toggle, spaceRequest: spaceRequest) }
                    if let spaceRequest { _ = self.spaceFloat.finish(spaceRequest) }
                    if !quietly { self.announce("Nothing is playing here") }
                }
            }
        }
    }

    /// Back into its tab, from macOS's picture in picture.
    func unpicture(_ tab: Tab? = nil) {
        if let tab {
            let frame = pictured == tab.id ? playback.picturedFrame : nil
            if pictured == tab.id {
                pictured = nil
                playback.picturedFrame = nil
            }
            if let frame { tab.built?.evaluateInSearch(NativePiP.off, in: frame) }
            tab.built?.evaluateInSearch(NativePiP.off)
            return
        }
        guard let id = pictured else { return }
        let frame = playback.picturedFrame
        pictured = nil
        playback.picturedFrame = nil
        let target = (tabs + parkedTabs).first { $0.id == id }?.built
        if let frame { target?.evaluateInSearch(NativePiP.off, in: frame) }
        target?.evaluateInSearch(NativePiP.off)
    }

    /// Clear PiP tracking when a tab's page process terminates.
    func clearPictureInPicture(for tab: Tab) {
        tab.setPictureInPicture(false)
        if pictured == tab.id {
            pictured = nil
            playback.picturedFrame = nil
        }
    }

    /// WebKit's own report that a tab's page entered or left macOS's picture
    /// in picture — whether Search asked for it or the page's own button did.
    @objc(_webView:hasVideoInPictureInPictureDidChange:)
    func webView(_ webView: WKWebView, hasVideoInPictureInPictureDidChange hasVideo: Bool) {
        // A tab sent to a small window or a peek while its video was out
        // hears PiP end there; missed, it stayed in picture in picture for good.
        guard let tab = anyTab(for: webView)
            ?? peekPage(of: webView)
            ?? littleTab(for: webView) else { return }
        tab.setPictureInPicture(hasVideo)
        // `pictured` stays Search's own: set only when its script answers
        // "in", so a PiP from the page's own button is never taken back.
        if !hasVideo, pictured == tab.id {
            pictured = nil
            playback.picturedFrame = nil
            if !floater.showing { playback.liftedAway = false }
        }
    }

    /// The button at the top right of macOS's picture in picture, back to the
    /// video. WebKit puts it back into its page only once that page is seen,
    /// and the page is most often a tab behind another one, or behind another
    /// app: until someone shows it, the button did nothing. Its tab comes to
    /// the front, in its window, with Search, and the tab you were on keeps
    /// its own video where it is rather than taking the window's place.
    @objc(_webViewFullscreenMayReturnToInline:)
    func webViewFullscreenMayReturnToInline(_ webView: WKWebView) {
        guard let tab = anyTab(for: webView) else { return }
        if let space = parked.first(where: { $0.value.tabs.contains { $0 === tab } })?.key {
            switchSpace(to: space)
        }
        guard tabs.contains(where: { $0 === tab }) else { return }
        let scrolled = pictured == tab.id && playback.scrolledOut
        if pictured == tab.id {
            pictured = nil
            playback.picturedFrame = nil
        }
        playback.liftedAway = false
        select(tab, floatPrevious: false)
        if scrolled { tab.built?.evaluateInSearch(ScrolledPast.toVideo) }
        windows.show(self)
        // The system PiP button can be clicked while another app is active.
        // Bring Search forward the same way as the floating window's button.
        guard !Store.testing else { return }
        NSApp.activate(ignoringOtherApps: true)
    }
}
