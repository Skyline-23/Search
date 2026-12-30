import Combine
import SwiftUI

/// The page, and the line over it: the site, and Open in Search when there
/// is somewhere to keep it (an extension's popup window has no such button).
struct LittleView: View {
    @ObservedObject var tab: Tab
    /// Its window's line at the foot; an extension's popup has none.
    var note: LittleNote? = nil
    /// Only small windows offer to keep the page in a space.
    var spaces: LittleSpaces?
    /// The browser whose window this is, for the accounts under a sign-in
    /// box and the code card, laid over the page (CardsOverPage); none for
    /// a window that has no such list.
    var cards: Browser? = nil

    /// The line lies over the page, which runs up under it (LittleGlass),
    /// rather than above it; an extension's popup window (no spaces) is
    /// the browser's and keeps the line on its ground, above the page.
    private var underLine: Bool { spaces != nil && LittleGlass.on(tab.services.prefs) }

    var body: some View {
        ZStack(alignment: .top) {
            ZStack {
                // Out from under the line until the page is scrolled.
                WebStage(page: tab.built ?? tab.web, top: underLine ? 34 : 0)
                if let cards { CardsOverPage(browser: cards, tab: tab.id) }
                // A page that never came says so, with Try again, as in a tab.
                if let failure = tab.failure {
                    Trouble(shortcuts: tab.services.windows?.shortcuts, message: failure, address: tab.failedAt ?? tab.address,
                            back: tab.canGoBack ? { tab.back() } : nil) { tab.reload() }
                        .transition(.opacity)
                }
                Swiping(pulling: tab.pulling, icons: tab.services.display.icons)
            }
            .animation(tab.services.prefs.motion.quick, value: tab.failure)
            // WebKit leaves the strip it holds the page out of clear, so the
            // band would blur the window's ground there until the page is
            // scrolled: the page's own colour instead, as Safari stretches
            // a page's top up under its toolbar (underPageBackgroundColor
            // paints only an overscroll, tried 11 Dec 2026).
            .background(underLine ? tab.pageColor.map(Color.init(nsColor:)) ?? Palette.ground : Palette.ground)
            .padding(.top, underLine ? 0 : 34)
            HStack(spacing: 0) {
                HStack(spacing: 10) {
                    // Room for the window's own buttons, which sit on this line.
                    Spacer().frame(width: 64)
                    Spacer(minLength: 0)
                    Text(site)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        // The end of a long name is the part that counts: the
                        // registrable domain, which a cut tail would lose.
                        .truncationMode(.head)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
                // The line is the window's title bar: a press there moves
                // the window and a double-click does what a title bar's does
                // (fills the screen and back, as System Settings says). The
                // page's view took the clicks a title bar would have had, and
                // a double-click did nothing. Not under Open in, which is a
                // real view's to press, as a strip lying over it would be.
                .background(LittleTitleStrip(spaces: spaces, titleBar: tab.services.prefs.titleBar))
                Group {
                    if let spaces {
                        OpenInPill(spaces: spaces, prefs: tab.services.prefs)
                    } else {
                        Spacer().frame(width: 64)
                    }
                }
                .padding(.trailing, 10)
            }
            .frame(height: 34)
            .modifier(LittleGlass.Band(on: underLine))
        }
        .overlay(alignment: .bottom) { if let note { LittleToast(note: note) } }
        .overlay { if let spaces { LittleSpacesMenu(spaces: spaces) } }
        .ignoresSafeArea()
    }

    /// The page on screen — not one still on its way, which a page can
    /// start and never finish — named as the site, or as what it is when
    /// it isn't a website, and marked when it came over plain http. Only
    /// what has arrived (`committed`): the address a pop-up was asked to
    /// open is not on screen until its page is. A page with nothing of its
    /// own yet, about:blank or blob:, is its opener's, and named as that.
    private var site: String {
        let arrived = tab.committed.flatMap { url -> URL? in
            ["about", "blob"].contains(url.scheme?.lowercased() ?? "") ? nil : url
        }
        guard let url = arrived ?? opened else { return "" }
        switch url.scheme?.lowercased() {
        case "https": return SiteCard.site(url)
        case "http": return "Not secure — " + SiteCard.site(url)
        case "chrome-extension", "webkit-extension": return "Extension page"
        default: return url.absoluteString == "about:blank" ? "" : "Not a website"
        }
    }

    /// What the tab that opened this one has on screen.
    private var opened: URL? {
        guard let id = tab.opener else { return nil }
        return tab.services.windows?.all.lazy.flatMap { $0.tabs }.first { $0.id == id }?.committed
    }
}

/// The small window's line as title bar (DragStrip), but not while the
/// spaces menu is open: the strip is a real view, and would take the click
/// on the line that closes the menu, as a click anywhere off it does.
private struct LittleTitleStrip: View {
    let spaces: LittleSpaces?
    let titleBar: any TitleBarPreferences

    var body: some View {
        if let spaces { Watching(spaces: spaces, titleBar: titleBar) }
        else { DragStrip(titleBar: titleBar) }
    }

    private struct Watching: View {
        @ObservedObject var spaces: LittleSpaces
        let titleBar: any TitleBarPreferences

        var body: some View {
            if !spaces.open { DragStrip(titleBar: titleBar) }
        }
    }
}

/// The small window's line as Maps has its toolbar on macOS 26 and later:
/// a blurred band across the top, the page running up under it, and
/// the one control on it in a capsule of Liquid Glass. Before 26, the line and
/// Open in keep the window's ground, as they were. Only with Settings ›
/// Appearance › Window › Glass on: a see-through window's link windows see
/// through too; off, they look as they always did.
@MainActor
enum LittleGlass {
    static func on(_ prefs: Preferences) -> Bool {
        if #available(macOS 26, *) { return prefs.glass }
        return false
    }

    /// The line's band, copied from Maps' toolbar on macOS 27: the page
    /// under the line blurred and its colors lifted, cut off on a hard
    /// edge with a light hairline. AppKit draws that edge only over an
    /// NSScrollView, never a WKWebView (tried 11 Dec 2026), so the band is
    /// Core Image filters on what lies behind it. Tuned against Maps on a
    /// dark map: Maps' band 58.4 luminance, sd 6.5; this one 55.8, sd 9.
    /// The ground itself when off.
    struct Band: ViewModifier {
        let on: Bool
        func body(content: Content) -> some View {
            if on {
                content
                    .background(Blur())
                    .overlay(alignment: .bottom) {
                        Color.white.opacity(0.12).frame(height: 0.5).allowsHitTesting(false)
                    }
            } else {
                content.background(Palette.ground)
            }
        }

        private struct Blur: NSViewRepresentable {
            func makeNSView(context: Context) -> Backdrop { Backdrop() }
            func updateNSView(_ view: Backdrop, context: Context) {}
        }

        final class Backdrop: NSView {
            init() {
                super.init(frame: .zero)
                wantsLayer = true
                layerUsesCoreImageFilters = true
                layer?.masksToBounds = true
                // A layer with nothing in it gets no backdrop to filter.
                layer?.backgroundColor = NSColor.white.withAlphaComponent(0.001).cgColor
                let blur = CIFilter(name: "CIGaussianBlur")
                blur?.setValue(28, forKey: kCIInputRadiusKey)
                let color = CIFilter(name: "CIColorControls")
                color?.setValue(2.0, forKey: kCIInputSaturationKey)
                color?.setValue(0.002, forKey: kCIInputBrightnessKey)
                backgroundFilters = [blur, color].compactMap { $0 }
            }

            required init?(coder: NSCoder) { nil }

            // The line's strip under it takes the presses.
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }
    }

    /// The pill's capsule: Liquid Glass from 26, the ground and its hairline before.
    struct Capsuled: ViewModifier {
        func body(content: Content) -> some View {
            if #available(macOS 26, *) {
                content.clipShape(Capsule()).glassEffect(.regular, in: Capsule())
            } else {
                content
                    .background(Palette.ground)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
            }
        }
    }
}

/// Open in Search, named for the space it opens in when there is more
/// than one, with a chevron beside it for the others: a page from a link
/// can go to another space than the one picked for it, without closing it
/// and opening the link again. One space, or spaces off: Open in Search.
struct OpenInPill: View {
    @ObservedObject var spaces: LittleSpaces
    @ObservedObject var prefs: Preferences
    @State private var hovering: Part?

    private enum Part { case open, more }
    static let font = Font.system(size: 11.5)

    var body: some View {
        let _ = prefs.usesSpaces
        let (label, others) = spaces.choices(home: spaces.home)
        if !others.isEmpty {
            HStack(spacing: 0) {
                Button {
                    spaces.choose()
                } label: {
                    // As wide as the name, up to a point: past it, the end goes.
                    Text(label)
                        .font(Self.font)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: min(LittleSpaces.width(of: label, size: 11.5), 180))
                        .padding(.leading, 10)
                        .padding(.trailing, 8)
                        .padding(.vertical, 5)
                        .background(hovering == .open ? Palette.hover : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 ? .open : (hovering == .open ? nil : hovering) }
                .help("\(label)   ⌘O")
                Rectangle().fill(Palette.hairline).frame(width: 1)
                Button {
                    spaces.toggle()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .rotationEffect(.degrees(spaces.open ? 180 : 0))
                        .padding(.horizontal, 7)
                        .frame(maxHeight: .infinity)
                        .background(hovering == .more || spaces.open ? Palette.hover : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 ? .more : (hovering == .more ? nil : hovering) }
                .help(spaces.shortcutAvailable
                      ? "Open in Another Space   \(LittleSpaces.shortcut.display)" : "Open in Another Space")
            }
            .fixedSize()
            .modifier(LittleGlass.Capsuled())
            .animation(prefs.motion.quick, value: hovering)
            .animation(prefs.motion.quick, value: spaces.open)
        } else {
            Button("Open in Search") { spaces.choose() }.buttonStyle(PillStyle(glass: LittleGlass.on(prefs)))
                .help("Open in Search   ⌘O")
        }
    }
}

/// Whether the small window's list of other spaces is out, and the row the
/// arrows have marked: kept by the window, whose keys move through it and
/// whose Escape puts it away before it would close the window.
@MainActor
final class LittleSpaces: ObservableObject {
    private weak var windows: Browsers?
    private let preferences: Preferences
    let shortcuts: ShortcutStore

    private let chosen: UUID?
    var home: UUID? { chosen ?? windows?.frontBrowser.spaceID }
    private let selected = PassthroughSubject<UUID?, Never>()
    var destinations: AnyPublisher<UUID?, Never> { selected.eraseToAnyPublisher() }

    func choose(_ space: UUID? = nil) {
        close()
        selected.send(space)
    }

    init(windows: Browsers, chosen: UUID?) {
        self.chosen = chosen
        self.windows = windows
        preferences = windows.preferences
        shortcuts = windows.shortcuts
    }

    /// What the pill says, and the spaces its menu lists: every space but
    /// the one it names, each profile's in the Spaces menu's order. No
    /// menu with one space, or spaces off: Open in Search.
    func choices(home: UUID?) -> (label: String, others: [LinkChooser.Row]) {
        let all = preferences.usesSpaces ? (windows?.linkChooser.allRows ?? []) : []
        guard all.count > 1 else { return ("Open in Search", []) }
        let here = all.first { $0.space == home }
        return ("Open in \(here?.name ?? "Search")", all.filter { $0.space != here?.space })
    }

    static let shortcut = KeyCombo("o", shift: true)
    var shortcutAvailable: Bool {
        shortcuts.customCommand(on: Self.shortcut) == nil
    }

    @Published var open = false
    @Published var marked: UUID?

    func toggle() {
        open.toggle()
        marked = nil
    }

    func close() {
        open = false
        marked = nil
    }

    /// The width a line of the system font needs, for a list and a pill
    /// only as wide as their longest name.
    static func width(of text: String, size: CGFloat) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width) + 1
    }

    /// The longest a name in the list runs before its end goes.
    static let longest: CGFloat = 200
}

/// The other spaces, in a list drawn in the small window under its chevron,
/// as wide as the longest name (to 200 points, the rest cut), never past
/// the window's foot. A click beside it puts it away.
struct LittleSpacesMenu: View {
    @ObservedObject var spaces: LittleSpaces
    @State private var hovering: UUID?

    private static let size: CGFloat = 13
    private static let row: CGFloat = 26
    private static let header: CGFloat = 22
    private static let inset: CGFloat = 5

    var body: some View {
        let others = spaces.choices(home: spaces.home).others
        if spaces.open, !others.isEmpty {
            let profiles = Set(others.map(\.profile)).count > 1
            let text = min(others.map { LittleSpaces.width(of: $0.name, size: Self.size) }.max() ?? 0, LittleSpaces.longest)
            // Icon, gap, name, and the row's own room either side.
            let width = 16 + 8 + text + 10 * 2 + Self.inset * 2 + 2
            let headers = profiles ? Set(others.map(\.profile)).count : 0
            let tall = CGFloat(others.count) * Self.row + CGFloat(headers) * Self.header + Self.inset * 2
            GeometryReader { room in
                ZStack(alignment: .topTrailing) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { spaces.close() }
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(others.enumerated()), id: \.element.space) { index, row in
                                if profiles, index == 0 || others[index - 1].profile != row.profile {
                                    Text(row.profile)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(Palette.muted)
                                        .lineLimit(1)
                                        .padding(.horizontal, 10)
                                        .frame(height: Self.header, alignment: .bottomLeading)
                                }
                                line(row)
                            }
                        }
                        .padding(Self.inset)
                    }
                    // No scroller's room taken from the names: it cut short ones.
                    .scrollIndicators(.never)
                    .scrollDisabled(tall <= room.size.height - 50)
                    .frame(width: width, height: min(tall, max(room.size.height - 50, Self.row + Self.inset * 2)))
                    .background(Palette.ground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
                    // Just under the pill, its right edge on the chevron's.
                    .padding(.top, 34 + 4)
                    .padding(.trailing, 10)
                    .transition(.opacity.combined(with: .offset(y: -4)))
                }
            }
        }
    }

    private func line(_ row: LinkChooser.Row) -> some View {
        let lit = hovering == row.space || spaces.marked == row.space
        return Button {
            spaces.choose(row.space)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: row.symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(row.tint ?? Palette.muted)
                    .frame(width: 16)
                Text(row.name)
                    .font(.system(size: Self.size))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: LittleSpaces.longest, alignment: .leading)
            }
            // Left-aligned by its frame, not a Spacer: the stack's spacing
            // before one took 8 points from the name and cut short ones.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .frame(height: Self.row)
            .background(lit ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 ? row.space : (hovering == row.space ? nil : hovering) }
        .help(row.name)
    }
}

/// A line said for a moment, as the browser's window says it (see
/// ContentView.announcement): an address copied.
@MainActor
final class LittleNote: ObservableObject {
    @Published private(set) var text: String?
    private var hush: DispatchWorkItem?

    func say(_ text: String) {
        self.text = text
        hush?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.text = nil }
        hush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7, execute: work)
    }
}

private struct LittleToast: View {
    @Environment(\.searchMotion) private var uiMotion
    @ObservedObject var note: LittleNote

    var body: some View {
        ZStack {
            if let text = note.text {
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 9)
                    .background(Palette.ground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
                    .shadow(color: .black.opacity(0.10), radius: 18, y: 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 24)
        .animation(uiMotion.settle, value: note.text)
        .allowsHitTesting(false)
    }
}

/// A website's sized pop-up or an extension's popup window: the
/// browser's tab on screen as the small window shows a page, the site over
/// it. Its tabs, checks and passwords are the browser's, as in any window.
struct PopupWindowView: View {
    @ObservedObject var browser: Browser

    var body: some View {
        if let tab = browser.active {
            LittleView(tab: tab, cards: browser).id(tab.id)
                .overlay(alignment: .bottom) {
                    VStack(spacing: 8) {
                        if let ask = browser.asking {
                            if ask.screen { ScreenQuestion(browser: browser, ask: ask) }
                            else { CaptureQuestion(browser: browser, ask: ask) }
                        }
                        if let offer = browser.offering { PasswordOffer(browser: browser, offer: offer) }
                    }
                    .padding(12)
                }
        } else {
            Palette.ground
        }
    }
}
