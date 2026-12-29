import SwiftUI

/// How far down its page a tab is. Its own object, watched by the fill in
/// the tab's pill alone: as part of the tab, every percent scrolled re-ran
/// everything that watches the tab — the page's stage, the buttons, the
/// row — two to four milliseconds of the window's time each, while WebKit
/// needed that thread to put the scrolled page on screen.
@MainActor
final class Reading: ObservableObject {
    @Published var value: Double = 0
}

/// A tab's sideways swipe, for its disc alone (see `Tab.pulling`).
final class Pulling: ObservableObject {
    @Published var pull: Pull?
}

/// The fill itself: the grey that grows from the left of the tab you are on
/// as you read down its page, in a width it is given.
struct ReadingFill: View {
    @Environment(\.searchMotion) private var uiMotion
    @ObservedObject var meter: Reading
    let width: CGFloat

    var body: some View {
        Rectangle()
            .fill(Palette.ink.opacity(0.055))
            .frame(width: width * meter.value)
            .animation(uiMotion.timed(.easeOut(duration: 0.15)), value: meter.value)
    }
}
