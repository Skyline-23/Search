import AppKit
import WebKit

extension Browser {
    // The same words written back (the field does, as it appears) aren't
    // a Next: Return and the buttons ask for that themselves.
    var needle: String {
        get { findSession.state.needle }
        set {
            let old = findSession.state.needle
            findSession.state.needle = newValue
            if !findSession.resetting, old != newValue { look(forward: true) }
        }
    }
    var matchCase: Bool {
        get { findSession.state.matchCase }
        set {
            let old = findSession.state.matchCase
            findSession.state.matchCase = newValue
            if !findSession.resetting, old != newValue { look(forward: true) }
        }
    }
    var wholeWords: Bool {
        get { findSession.state.wholeWords }
        set {
            let old = findSession.state.wholeWords
            findSession.state.wholeWords = newValue
            if !findSession.resetting, old != newValue { look(forward: true) }
        }
    }
    /// Set when the page doesn't hold what was asked for.
    private(set) var missed: Bool {
        get { findSession.state.missed }
        set { findSession.state.missed = newValue }
    }
    private(set) var findFocus: Int {
        get { findSession.state.focus }
        set { findSession.state.focus = newValue }
    }
    /// The count and which match is current, as the page last answered.
    private(set) var findResult: PageFind.Result? {
        get { findSession.state.result }
        set { findSession.state.result = newValue }
    }

    var findBusy: Bool { findSession.requests.busy }

    var findStatus: String? {
        guard !needle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let result = findResult else { return nil }
        guard result.available else { return "Search unavailable" }
        if result.nativeFallback {
            if wholeWords && !result.wholeWordsAvailable { return "Whole words unavailable" }
            return result.found ? "Match found" : "No matches"
        }
        guard let index = result.index, let count = result.count, count > 0 else { return "No matches" }
        return "\(index) of \(count)\(result.more ? "+" : "")"
    }

    func openFind() {
        if toLittle("edit.find") { return }
        if tabInFront?.page?.kind == .settings {
            settingsFind += 1
            return
        }
        guard tabInFront?.isWeb == true else { return }
        finding = true
        findFocus += 1
    }

    func closeFind() {
        guard finding || !needle.isEmpty || findResult != nil else { return }
        // The page's own selection back, and the match's highlight gone.
        resetFindState()
        // The keyboard back to the page, as in Safari. Left with the window,
        // the Mac's keyboard navigation handed it to the first button next.
        if let web = tabInFront?.built, let window = web.window,
           window.firstResponder === window || window.firstResponder is NSText {
            window.makeFirstResponder(web)
        }
    }

    func look(forward: Bool, showsIndicator: Bool = true) {
        findSession.indicator.dismiss()
        // The page being read: a peek, while it is over the tab's (#2799).
        guard let tab = tabInFront else {
            missed = false
            findResult = nil
            return
        }

        guard !needle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            missed = false
            findResult = nil
            guard findSession.requests.spec != nil || findSession.web != nil else { return }
            let web = findSession.web ?? tab.built
            findSession.forget()
            if let web { findSession.clear(web) }
            return
        }

        let web = tab.web
        let spec = FindRequests.Spec(tab: tab.id, query: needle, matchCase: matchCase, wholeWords: wholeWords)
        findSession.requests.enqueue(spec, newPage: findSession.web !== web, forward: forward)
        findSession.web = web
        askFind(showsIndicator: showsIndicator)
    }

    /// Sends what is waiting to the page, unless a question is still out:
    /// its answer sends the next one.
    private func askFind(showsIndicator: Bool = true) {
        guard let web = findSession.web, let request = findSession.requests.next() else { return }
        let spec = request.spec
        Task { [weak self, weak web] in
            guard let self else { return }
            guard let web, self.tabInFront?.id == spec.tab, self.tabInFront?.built === web else {
                if self.findSession.requests.finish(request) { self.askFind() }
                return
            }
            let result = await self.findSession.page.update(
                on: web,
                query: spec.query,
                matchCase: spec.matchCase,
                wholeWords: spec.wholeWords,
                centers: self.prefs.findCenters,
                steps: request.steps,
                generation: request.generation
            )
            // Something newer took over while the page was answering.
            guard self.findSession.requests.finish(request) else { return }
            if !result.stale, self.findSession.requests.isCurrent(request),
               self.tabInFront?.id == spec.tab, self.tabInFront?.built === web {
                self.findResult = result
                self.missed = result.available && !result.found
                    && (!result.nativeFallback || !spec.wholeWords || result.wholeWordsAvailable)
                if showsIndicator, self.finding, !self.findBusy, self.prefs.findCenters,
                   let indicator = result.indicator {
                    self.findSession.indicator.show(indicator, on: web, reducesMotion: self.prefs.motion.systemReducesMotion)
                }
            }
            self.askFind()
        }
    }

    /// Nothing asked or waiting any more; whatever answer is out is dropped.
    private func resetFindState() {
        let web = findSession.web
        findSession.forget()
        findSession.resetting = true
        finding = false
        needle = ""
        matchCase = false
        wholeWords = false
        findSession.resetting = false
        findResult = nil
        missed = false
        if let web { findSession.clear(web) }
    }

    /// A tab or document changed under an open find bar. Keep what was typed,
    /// but retire every result and callback tied to the page that just left.
    func invalidateFindPage(retryOnActiveTab: Bool) {
        let web = findSession.web
        findSession.forget()
        findResult = nil
        missed = false
        if let web { findSession.clear(web) }
        guard retryOnActiveTab, finding,
              !needle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let tab = tabInFront, !tab.loading, tab.isWeb else { return }
        look(forward: true, showsIndicator: false)
    }

    /// A peek came over the page or went: an open find bar goes with the
    /// page now in front, as it does from one tab to the next (#2799).
    func followFind() {
        guard finding || findSession.requests.spec != nil, findSession.requests.spec?.tab != tabInFront?.id else { return }
        invalidateFindPage(retryOnActiveTab: true)
    }
}
