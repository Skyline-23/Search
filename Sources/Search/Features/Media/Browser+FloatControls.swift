import Foundation

extension Browser {
    /// The floating video's buttons answer the window whose video it is:
    /// set as it comes out of one (see lift).
    func ownFloater() {
        floater.onReturn = { [weak self, weak floater] in
            // The window it came out of is gone: the little one closes, and
            // nothing else comes up.
            guard let self else { floater?.drop(); return }
            // The window closes first, and unconditionally. Hanging that on
            // finding the tab again is how a little window survives the button
            // meant to dismiss it.
            let came = self.floating
            self.land()
            self.floater.returnedTo = nil
            guard let came else { return }
            if let space = self.parked.first(where: { $0.value.tabs.contains { $0.id == came } })?.key {
                self.switchSpace(to: space)
            }
            // Its tab gone (closed, or put to sleep with its window): the
            // little window was all there was to close.
            guard let tab = self.tabs.first(where: { $0.id == came }) else { return }
            self.select(tab)
            // This window to the front, wherever it is (another desktop, behind
            // another profile's, minimized), and no other. The first of the
            // app's windows was brought forward before: often another browser
            // window, a profile's tucked one or a closed one, or the launcher —
            // "a random new window" (idea 1177).
            guard self.isOpen || self.tucked, !self.retired else { return }
            self.floater.returnedTo = self
            // Never a test run's: a probe started hidden stays off every screen.
            guard !Store.testing else { return }
            windows.show(self)
        }
        floater.onSkip = { [weak self] seconds in
            guard let self, let id = self.floating,
                  let tab = (self.tabs + self.parkedTabs).first(where: { $0.id == id })
            else { return }
            tab.web.evaluateInSearch(Isolate.skip(seconds), in: self.playback.floatingFrame)
            tab.services.connections.interacted(with: tab.web)
        }
        floater.onSeek = { [weak self] seconds in
            guard let self, let id = self.floating,
                  let tab = (self.tabs + self.parkedTabs).first(where: { $0.id == id })
            else { return }
            tab.web.evaluateInSearch(Isolate.seek(to: seconds), in: self.playback.floatingFrame)
            tab.services.connections.interacted(with: tab.web)
        }
        floater.onSkipAd = { [weak self] in
            guard YouTubePiPSkip.enabled, let self, self.playback.floatingFrame == nil, let id = self.floating,
                  let tab = (self.tabs + self.parkedTabs).first(where: { $0.id == id }),
                  let page = tab.built, YouTubePiPSkip.isYouTube(page.url)
            else { return }
            page.evaluateInSearch(YouTubePiPSkip.floating(hosts: YouTubeAds.hostsThisRun, arm: true)) { [weak self, weak page] result in
                MainActor.assumeIsolated {
                    guard let page, self?.floating == id else { return }
                    YouTubePiPSkip.activate(page, armed: result)
                }
            }
        }
        floater.onProgress = { [weak self] answer in
            guard let self, let id = self.floating,
                  let tab = (self.tabs + self.parkedTabs).first(where: { $0.id == id }),
                  let page = tab.built
            else { return }
            let hosts = self.playback.floatingFrame == nil && YouTubePiPSkip.enabled && YouTubePiPSkip.isYouTube(page.url)
                ? YouTubeAds.hostsThisRun : []
            page.evaluateInSearch(Isolate.controls(skipAdHosts: hosts), in: self.playback.floatingFrame) { found in
                MainActor.assumeIsolated {
                    guard let state = found as? [Any], state.count == 4,
                          let through = state[0] as? Double,
                          let playing = state[1] as? Bool
                    else { return }
                    answer(through, playing, state[2] as? Bool == true, state[3] as? Double ?? 0)
                }
            }
        }
        floater.onPlayPause = { [weak self] answer in
            guard let self, let id = self.floating,
                  let tab = (self.tabs + self.parkedTabs).first(where: { $0.id == id })
            else { return }
            tab.web.evaluateInSearch(Isolate.toggle, in: self.playback.floatingFrame) { playing in
                MainActor.assumeIsolated { answer((playing as? Bool) ?? true) }
            }
            tab.services.connections.interacted(with: tab.web)
        }
        floater.onGone = { [weak self] answer in
            guard let self, let id = self.floating,
                  let tab = (self.tabs + self.parkedTabs).first(where: { $0.id == id })
            else { return }
            guard let frame = self.playback.floatingFrame else {
                tab.web.evaluateInSearch(Isolate.gone) { gone in
                    MainActor.assumeIsolated { answer((gone as? Bool) == true) }
                }
                return
            }
            tab.web.evaluateInSearch(Isolate.frameGone) { [weak tab] hostGone in
                MainActor.assumeIsolated {
                    if (hostGone as? Bool) == true {
                        answer(true)
                        return
                    }
                    guard let tab else { answer(true); return }
                    tab.web.evaluateInSearch(Isolate.gone, in: frame) { frameGone in
                        MainActor.assumeIsolated {
                            // nil means the subframe navigated or was destroyed.
                            answer((frameGone as? Bool) ?? true)
                        }
                    }
                }
            }
        }
        floater.onClose = { [weak self] in self?.land() }
    }
}
