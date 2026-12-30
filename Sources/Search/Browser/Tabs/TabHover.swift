import SwiftUI

extension View {
    /// The system can hold a hover action until the next layout, even after
    /// the removal animation ends. A closure that captures the row also
    /// keeps its tab and subscriptions. Only the hover state needs to stay.
    func onHover(updating hovering: Binding<Bool>) -> some View {
        onHover { hovering.wrappedValue = $0 }
    }

    /// A square or tile can ask for a preview without owning its page.
    func onHover(updating hovering: Binding<Bool>, previewing tab: Tab?, in browser: Browser) -> some View {
        onHover { [weak browser, weak tab] over in
            hovering.wrappedValue = over
            if let browser, let tab { browser.popovers.pinPreview.hover(over, tab: tab, in: browser) }
        }
    }
}
