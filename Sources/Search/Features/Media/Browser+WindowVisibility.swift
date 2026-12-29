import AppKit
import WebKit

extension Browser {
    /// Stepping away from a tab. A video you were watching does not stop
    /// existing because you went to look something up.
    func leaving(spaceRequest: UUID? = nil) {
        guard prefs.floatsOnLeave, spaceFloat.pending == nil || spaceFloat.pending == spaceRequest else { return }
        // A Meet call gets Meet's own window instead (MeetPiP.switched).
        if let active, active.meetPiPArmed, prefs.meetPolicy.applies(active.built?.url) { return }
        lift(active, quietly: true, otherwise: otherPane, spaceRequest: spaceRequest)
    }

    /// Whether any tab in this window currently has a video in macOS's picture
    /// in picture — either sent there by Search (`pictured`) or entered from
    /// the page itself (`tab.inPictureInPicture`).
    var hasPictureInPicture: Bool { hasPictureInPicture(besides: nil) }

    /// The same, leaving `tab` out: the tab being sent to picture in picture
    /// may already be reported there by WebKit before the script answers.
    func hasPictureInPicture(besides tab: Tab?) -> Bool {
        (pictured != nil && pictured != tab?.id)
            || (tabs + parkedTabs).contains { $0 !== tab && $0.inPictureInPicture }
    }

    func leavingSpace() {
        guard prefs.floatsOnLeave, !floater.showing, !hasPictureInPicture,
              let request = spaceFloat.begin() else { return }
        leaving(spaceRequest: request)
    }

    func returnSpaceVideo() {
        if let id = floating, visibleTabIDs.contains(id) { land() }
        if let id = pictured, visibleTabIDs.contains(id), !playback.scrolledOut { unpicture() }
    }

    func finishSpaceFloat(_ request: UUID?, tab: Tab, system: Bool, frame: WKFrameInfo? = nil) -> Bool {
        guard let request else { return true }
        let current = spaceFloat.finish(request)
        guard current, (tabs + parkedTabs).contains(where: { $0 === tab }),
              !visibleTabIDs.contains(tab.id), !floater.showing,
              !hasPictureInPicture(besides: system ? tab : nil) else {
            tab.built?.evaluateInSearch(system ? NativePiP.off : Isolate.off, in: frame)
            if !system, frame != nil { tab.built?.evaluateInSearch(Isolate.off) }
            return false
        }
        return true
    }

    /// With a split on screen, the page beside the focused one: what floats
    /// when the focused one has nothing playing.
    var otherPane: Tab? {
        guard let pair = activeSplit, let id = activeID else { return nil }
        return tabs.first { $0.id == pair.partner(of: id) }
    }

    /// Whether the window is minimised, on another Space, or parked offscreen.
    static func windowAway(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        if window.isMiniaturized { return true }
        // An unordered window has no useful Space or screen geometry.
        guard window.isVisible else { return false }
        return !window.isOnActiveSpace || windowParked(window)
    }

    static func windowParked(_ window: NSWindow) -> Bool {
        // AeroSpace can leave a one-point strip on the active Space.
        let screens = NSScreen.screens
        let frame = window.frame
        return !screens.isEmpty && !screens.contains { screen in
            let onScreen = screen.frame.intersection(frame)
            return !onScreen.isNull && onScreen.width > 1 && onScreen.height > 1
        }
    }

    func appLeft() {
        // A watch from a leave not yet come back from goes: kept, a second
        // leave left it on for good, to lift the video at any later
        // occlusion change while Search was in the background.
        stopAwayWatch()
        guard prefs.floatsAway, spaceFloat.pending == nil, windows.front == nil || windows.front === self else { return }
        // The video stays in its page while the window is still in view on
        // any screen. Window managers may move it after Search loses focus.
        if let window, window.occlusionState.contains(.visible), !Self.windowAway(window) {
            playback.watchingAwayMove = true
            // Preserve playback in place when working on another display.
            let pointer = NSEvent.mouseLocation
            let pointerScreen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            let windowScreen = window.screen
            if windowScreen == nil || pointerScreen == nil || windowScreen == pointerScreen {
                playback.awayWatch = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.awayWindowOccluded() }
                }
            }
            return
        }
        liftAway(offscreen: window.map { $0.isVisible && !$0.isMiniaturized && Self.windowParked($0) } == true)
    }

    /// The window, left in view when the app was left, has gone out of sight.
    private func awayWindowOccluded() {
        guard !NSApp.isActive, let window, !window.occlusionState.contains(.visible) else { return }
        stopAwayWatch()
        liftAway(offscreen: window.isVisible && !window.isMiniaturized && Self.windowParked(window))
    }

    func windowMoved(appActive: Bool? = nil) {
        guard let window else { return }
        let active = appActive ?? NSApp.isActive
        let parked = Self.windowParked(window)
        let wasParked = playback.windowWasParked
        playback.windowWasParked = parked
        if !parked {
            windowVisibilityChanged(appActive: active)
        } else if !wasParked, window.isVisible, !window.isMiniaturized,
                  prefs.floatsAway, spaceFloat.pending == nil, active || playback.watchingAwayMove || playback.liftedAway {
            // A workspace switch can give focus to another Search window.
            stopAwayWatch()
            liftAway(offscreen: true)
        }
    }

    private func liftAway(offscreen: Bool) {
        if offscreen, playback.liftedAway {
            playback.liftedOffscreen = true
            return
        }
        // Search can activate and leave again while the same video is out.
        guard !floater.showing, prefs.floatStyle != .system || !hasPictureInPicture else { return }
        playback.liftedAway = true
        playback.liftedOffscreen = offscreen
        lift(active, quietly: true, otherwise: otherPane)
    }

    func stopAwayWatch() {
        playback.watchingAwayMove = false
        if let awayWatch = playback.awayWatch { NotificationCenter.default.removeObserver(awayWatch) }
        playback.awayWatch = nil
    }

    /// Back, and still on the tab it came from: into the tab again, once this
    /// window is actually on the active desktop and unminimised (#1886).
    func appBack() {
        stopAwayWatch()
        windowReturned(appActive: true)
    }

    /// This window came back onto the active desktop, became key, or left the
    /// Dock while Search is active: return an auto-lifted video that `appBack()`
    /// kept out while the window was away (#1886).
    func windowReturned(appActive: Bool? = nil) {
        let active = appActive ?? NSApp.isActive
        guard playback.liftedAway, active, !Self.windowAway(window) else { return }
        // Activation can come from another window while this one is still covered.
        if playback.liftedOffscreen, window?.occlusionState.contains(.visible) != true { return }
        returnLiftedAway()
    }

    func windowVisibilityChanged(appActive: Bool? = nil) {
        // A window can move back onto the display while still covered.
        guard playback.liftedAway, window?.occlusionState.contains(.visible) == true else { return }
        windowReturned(appActive: appActive)
    }

    private func returnLiftedAway() {
        defer { playback.liftedAway = false }
        if playback.liftedAway, let id = floating, id == activeID { land() }
        if playback.liftedAway, let id = pictured, id == activeID, !playback.scrolledOut { unpicture() }
    }
}
