import AppKit
import Combine
import SwiftUI

// Search › About Search: the icon, the name and the version, as the
// standard panel shows them, with a What's New button under the version
// line that brings back this version's card (idea 968). A window of our
// own, because the standard panel takes no button.

@MainActor
final class AboutWindow {
    private weak var windows: Browsers?
    private var window: NSWindow?
    private var selection: AnyCancellable?

    init(windows: Browsers) {
        self.windows = windows
    }

    /// Shown, or brought forward if it is already up. Never in a test run:
    /// a probe stays off every screen (the view is drawn by the bench).
    func show() {
        guard !Store.testing, let windows else { return }
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let content = AboutView(enrollment: windows.enrollment)
        selection = content.actions.sink { [weak self, weak windows] action in
            guard let windows else { return }
            switch action {
            case .website:
                Links.openWebsite(in: windows)
            case .whatsNew:
                self?.close()
                let browser = windows.frontBrowser
                browser.window?.makeKeyAndOrderFront(nil)
                WhatsNew.showAgain(in: browser)
            }
        }
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    func close() {
        selection = nil
        window?.close()
        window = nil
    }
}

/// What the About window holds. Its own view, so the bench can draw it.
struct AboutView: View {
    let enrollment: OptIn.Enrollment
    enum Action { case website, whatsNew }
    let actions = PassthroughSubject<Action, Never>()

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .padding(.bottom, 10)
            Text(verbatim: "Search")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.ink)
            Text(verbatim: AboutView.versionLine)
                .font(.system(size: 11))
                .foregroundStyle(Palette.muted)
                .textSelection(.enabled)
                .padding(.top, 3)
            // The site, as a link: a web search for "Search" no longer
            // finds it first.
            Button { actions.send(.website) } label: {
                Text(verbatim: Links.website.host() ?? "searchbrowser.app")
                    .font(.system(size: 11))
                    .underline()
                    .foregroundStyle(Palette.muted)
            }
            .buttonStyle(.plain)
            .help("Open searchbrowser.app in a tab")
            .padding(.top, 3)
            if WhatsNew.current != nil {
                Button("What's New") { actions.send(.whatsNew) }.buttonStyle(PillStyle())
                    .padding(.top, 12)
            }
            // For now: the iPhone beta's waitlist (IPhoneAsk.swift).
            IPhoneAskLine(spot: .about, enrollment: enrollment, centred: true)
                .padding(.top, 16)
            Text(verbatim: AboutView.copyright)
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.faint)
                .padding(.top, 16)
        }
        .padding(.top, 34)
        .padding(.bottom, 20)
        .padding(.horizontal, 28)
        .frame(width: 320)
        .background(Palette.ground)
    }

    /// As the standard panel writes it: "Version 1.0.18 (202611221830)".
    static var versionLine: String {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? "Version \(Updater.version)" : "Version \(Updater.version) (\(build))"
    }

    static var copyright: String {
        Bundle.main.infoDictionary?["NSHumanReadableCopyright"] as? String ?? "© Office Commun · Search"
    }
}
