import Combine
import WebKit

extension Browser {
    /// A button press can always interrupt a pending page check. At most
    /// one presence check and the latest control-bar read are observed.
    func ownFloater() {
        let commands = floater.commands.flatMap { [weak self, weak floater] command -> AnyPublisher<Float.Update, Never> in
            guard let self else {
                floater?.drop()
                return Empty().eraseToAnyPublisher()
            }
            return self.controlVideo(command)
        }
        let progress = floater.progressRequests.map { [weak self] in
            self?.readProgress() ?? Empty().eraseToAnyPublisher()
        }.switchToLatest()
        let presence = floater.presenceChecks.flatMap(maxPublishers: .max(1)) { [weak self] in
            self?.checkVideo() ?? Empty().eraseToAnyPublisher()
        }
        floater.follow(Publishers.Merge3(commands, progress, presence))
    }

    private var floatingTab: Tab? {
        guard let id = floating else { return nil }
        return tabs.first { $0.id == id } ?? parkedTabs.first { $0.id == id }
    }

    private func controlVideo(_ command: Float.Command) -> AnyPublisher<Float.Update, Never> {
        let nothing = Empty<Float.Update, Never>().eraseToAnyPublisher()
        switch command {
        case .returnToTab:
            returnToVideo()
        case .close:
            land()
        case .skipAd:
            guard prefs.floatYouTubeSkipAd, playback.floatingFrame == nil,
                  let tab = floatingTab, let page = tab.built
            else { return nothing }
            let hosts = YouTubePiPSkip.hosts(for: page)
            guard !hosts.isEmpty else { return nothing }
            let id = tab.id
            return page.evaluation(YouTubePiPSkip.floating(hosts: hosts, arm: true))
                .handleEvents(receiveOutput: { [weak self, weak page] result in
                    guard let page, self?.floating == id else { return }
                    YouTubePiPSkip.activate(page, armed: result)
                })
                .compactMap { _ in nil as Float.Update? }
                .eraseToAnyPublisher()
        case .playPause:
            guard let tab = floatingTab else { return nothing }
            let result = tab.web.evaluation(Isolate.toggle, in: playback.floatingFrame)
            tab.services.connections.interacted(with: tab.web)
            return result.map { Float.Update.playing(($0 as? Bool) ?? true) }.eraseToAnyPublisher()
        case .skip(let seconds):
            stepVideo(Isolate.skip(seconds))
        case .seek(let seconds):
            stepVideo(Isolate.seek(to: seconds))
        }
        return nothing
    }

    private func stepVideo(_ script: String) {
        guard let tab = floatingTab else { return }
        tab.web.evaluateInSearch(script, in: playback.floatingFrame)
        tab.services.connections.interacted(with: tab.web)
    }

    private func readProgress() -> AnyPublisher<Float.Update, Never> {
        guard let page = floatingTab?.built else { return Empty().eraseToAnyPublisher() }
        let hosts = playback.floatingFrame == nil && prefs.floatYouTubeSkipAd
            ? YouTubePiPSkip.hosts(for: page) : []
        return page.evaluation(Isolate.controls(skipAdHosts: hosts), in: playback.floatingFrame)
            .compactMap { found -> Float.Update? in
                guard let state = found as? [Any], state.count == 4,
                      let through = state[0] as? Double, let playing = state[1] as? Bool else { return nil }
                return .progress(through: through, playing: playing, canSkipAd: state[2] as? Bool == true,
                                 duration: state[3] as? Double ?? 0)
            }.eraseToAnyPublisher()
    }

    private func checkVideo() -> AnyPublisher<Float.Update, Never> {
        guard let tab = floatingTab else { return Empty().eraseToAnyPublisher() }
        guard let frame = playback.floatingFrame else {
            return tab.web.evaluation(Isolate.gone)
                .compactMap { $0 as? Bool == true ? Float.Update.ended : nil }.eraseToAnyPublisher()
        }
        // A player inside an iframe can disappear with the host or on
        // its own. Keep the old frame-failure fallback in either case.
        return tab.web.evaluation(Isolate.frameGone)
            .flatMap { [weak tab] hostGone -> AnyPublisher<Bool, Never> in
                guard hostGone as? Bool != true, let tab else { return Just(true).eraseToAnyPublisher() }
                return tab.web.evaluation(Isolate.gone, in: frame).map { ($0 as? Bool) ?? true }.eraseToAnyPublisher()
            }
            .compactMap { $0 ? Float.Update.ended : nil }.eraseToAnyPublisher()
    }

    private func returnToVideo() {
        // The window closes first, and unconditionally. Hanging that on
        // finding the tab again is how a little window survives the button
        // meant to dismiss it.
        let came = self.floating
        self.land()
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
}
