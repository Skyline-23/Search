import Foundation

extension Browser {
    func arrivedQuietly(at space: UUID) -> Bool {
        guard let quiet = spaceMotion.quietArrival, quiet.space == space else { return false }
        return Date().timeIntervalSince(quiet.at) < 1
    }

    /// Where the map draws this space's rows scrolled to: as the column is,
    /// unless that is where it would draw them anyway, its tab in front in
    /// the middle, as it is once the space has come. Told every time, its
    /// rows in sight were all made again as a swipe set off.
    func mapScroll(fits: Bool) -> CGFloat? {
        let scrolled = fits ? 0 : spaceMotion.columnScrolled.flatMap { $0.space == spaceID ? $0.y : nil }
        guard let scrolled, abs(scrolled - (spaceMotion.mapScrolled[spaceID] ?? scrolled)) >= 0.5 else { return nil }
        return scrolled
    }
    var spaceSwipe: CGFloat {
        get { spaceMotion.offset.value }
        set {
            spaceMotion.offset.value = newValue
            let side = newValue > 0 ? 1 : newValue < 0 ? -1 : 0
            if side != spaceMotion.swipeSide.value { spaceMotion.swipeSide.value = side }
            // The colour goes with the rows (WashMix.swift).
            mixWash(newValue)
        }
    }
}
