import SwiftUI

extension Browser {
    /// This profile's downloads button: its circle shows only its downloads.
    var gauge: FetchGauge { fetches.gauge(of: profileID) }

    /// How the Saved line comes and goes: its spring, or with Reduce Motion
    /// a short fade, which moves nothing.
    var lineMotion: Animation { self.prefs.motion.settle ?? .easeOut(duration: 0.2) }

    func announce(_ text: String, file: URL? = nil, tab: Tab.ID? = nil, symbol: String? = nil, seconds: Double? = nil) {
        // Its coming and going animated here, where it is put up and taken
        // away: an animation on the line itself began only once it was
        // there, so it came in half-animated, juddering, and went with none.
        // One already up takes the new words at once.
        withAnimation(announcement == nil ? self.lineMotion : nil) {
            announcement = text
            announcedFile = file
            announcedTab = tab
            announcedSymbol = symbol
        }
        hush?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(self.lineMotion) {
                self.announcement = nil
                self.announcedFile = nil
                self.announcedTab = nil
                self.announcedSymbol = nil
            }
        }
        hush = work
        // Long enough to reach for, with something to click.
        let seconds = seconds ?? (file != nil ? (symbol != nil ? 6 : 4) : (tab != nil || symbol != nil ? 3 : 1.7))
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
