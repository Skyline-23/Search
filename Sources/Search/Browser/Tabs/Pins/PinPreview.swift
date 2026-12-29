import AppKit
import Combine
import SwiftUI

// A glance at a tab (idea 1205): rest the pointer on any tab in the column,
// a pinned square or a row (#1834), and, after a moment, a small card beside
// it shows a picture of its page, its title and, for a mailbox, how many are
// unread — the way Chrome's tab hover cards and Arc's previews do, without
// going to it. Moving along the tabs while one is up shows the next at once.
//
// Only what is already there is shown: a page that is loaded is pictured as
// it is, one asleep by the picture kept for its waking, and one never opened
// since launch by its name alone. Nothing is loaded or woken to be shown.
//
// The card is drawn only: clicks go through it, and it goes as the pointer
// leaves the tab, at a click, or as Search goes to the back. Settings ›
// Spaces › Pins › Preview pins on hover, on unless turned off; every tab
// with Preview every tab on hover, off unless turned on (#2057).

/// What a page's title says is waiting, beyond the "(3) …" at its front
/// that Unread reads: a mailbox's own way of saying it, "Inbox (3) – … –
/// Gmail".
enum Glance {
    /// Webmail that says its unread count inside its title.
    static let mailHosts: Set<String> = ["mail.google.com", "outlook.live.com", "outlook.office.com",
                                         "outlook.office365.com", "mail.proton.me", "app.fastmail.com",
                                         "mail.yahoo.com", "mail.zoho.com", "app.hey.com"]

    /// The unread count, as the pin's badge shows one: "3", "99+"; nil for none.
    static func unread(title: String, host: String?) -> String? {
        if let front = Unread.count(in: title) { return front }
        guard let host = host?.lowercased(), mailHosts.contains(host) else { return nil }
        // The mailbox's own part, before the account and the site's name.
        let first = title.components(separatedBy: " - ").first ?? title
        let part = first.components(separatedBy: " – ").first ?? first
        guard let open = part.firstIndex(of: "("), let close = part[open...].firstIndex(of: ")") else { return nil }
        let inside = part[part.index(after: open)..<close].replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: ".", with: "").replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: " ", with: "")
        return Unread.count(in: "(\(inside))")
    }
}

@MainActor
final class PinPreview {
    private let input: WindowInput?

    init(input: WindowInput?) {
        self.input = input
    }

    deinit {
        if let panel {
            Task { @MainActor in
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
        }
    }

    /// How long the pointer rests before the first card; the next pin's
    /// while one is up.
    static let firstDelay: TimeInterval = 0.6
    static let nextDelay: TimeInterval = 0.08

    private var panel: NSPanel?
    private weak var shownTab: Tab?
    /// The windows the shown card, and the one waiting to be, hang from:
    /// nil for the column's own window (anchor-less) or none at all.
    private weak var shownFrom: NSWindow?
    private weak var pendingFrom: NSWindow?
    private var waiting: AnyCancellable?
    private var leaving: AnyCancellable?
    private var monitor: AnyCancellable?
    private var resign: AnyCancellable?
    /// For the bench: the last card asked for, shown or not, and why not.
    private(set) var last: [String: Any] = [:]

    var isShown: Bool { panel != nil }

    /// The pointer onto a tab's square or row (`on`) or off it. `anchor` is
    /// the view the card hangs from when the tab is not in the column, as in
    /// a peek list.
    func hover(_ on: Bool, tab: Tab, in browser: Browser, anchor: NSView? = nil) {
        waiting = nil
        picture = nil
        pendingFrom = nil
        guard on else {
            // Leave the old card up while crossing to the next anchor.
            leaving = Just(()).delay(for: .milliseconds(120), scheduler: DispatchQueue.main)
                .sink { [weak self] in self?.hide() }
            return
        }
        guard browser.prefs.pinPreviews else { return }
        leaving = nil
        pendingFrom = anchor?.window
        let anchored = anchor != nil
        let delay = panel == nil ? Self.firstDelay : Self.nextDelay
        waiting = Just(()).delay(for: .seconds(delay), scheduler: DispatchQueue.main)
            .sink { [weak self, weak tab, weak browser, weak anchor] in
                guard let tab, let browser, !anchored || anchor != nil else { return }
                self?.show(tab, in: browser, anchor: anchor)
            }
    }

    /// Why a card for `tab` would not be shown now, nil when it would.
    /// `anchor`, when given, is the place the card hangs from, in place of
    /// the tab's own square or row.
    static func refusal(_ tab: Tab, in browser: Browser, anchor: NSView? = nil) -> String? {
        if !browser.prefs.pinPreviews { return "off" }
        // Any tab, not only a pin, with Preview every tab on hover (#2057).
        if tab.pin == nil, !browser.prefs.tabPreviews { return "not a pin" }
        if browser.active === tab { return "the tab in front" }
        if browser.visibleTabIDs.contains(tab.id) { return "the tab in front" }
        if browser.editingPin == tab.id { return "being renamed" }
        if NSEvent.pressedMouseButtons != 0 { return "a button is down" }
        guard let window = browser.window, window.isVisible, window.isKeyWindow, NSApp.isActive else {
            return "window not in front"
        }
        if anchor == nil, browser.tabEditor.anchors.pin(for: tab.id, in: window) == nil { return "no place" }
        return nil
    }

    private func show(_ tab: Tab, in browser: Browser, anchor: NSView?) {
        let why = Self.refusal(tab, in: browser, anchor: anchor)
        last = ["tab": tab.id.uuidString, "shown": why == nil, "why": why ?? "",
                "unread": Self.glance(tab) ?? "", "picture": !tab.asleep || tab.hasKeptPicture]
        guard why == nil else { return }
        if shownTab === tab, panel != nil { return }
        // The picture first, so the card comes in at its size: the one
        // kept for a sleeping page, or the page as it is. A private tab's
        // page is never pictured outside it.
        guard !tab.shy else { return present(tab, picture: nil, in: browser, anchor: anchor) }
        let anchored = anchor != nil
        picture = tab.preview(width: PinPreviewCard.width)
            .sink { [weak self, weak tab, weak browser, weak anchor] image in
                guard let tab, let browser, !anchored || anchor != nil else { return }
                self?.present(tab, picture: image, in: browser, anchor: anchor)
            }
    }

    private var picture: AnyCancellable?

    private func present(_ tab: Tab, picture: NSImage?, in browser: Browser, anchor: NSView?) {
        // Still on it, and still nothing in the way. A weak anchor that has
        // gone (its list closed) is a refusal too.
        guard Self.refusal(tab, in: browser, anchor: anchor) == nil, let window = browser.window,
              let square = anchor ?? browser.tabEditor.anchors.pin(for: tab.id, in: window) else { return }
        hide()
        shownTab = tab
        shownFrom = square.window
        last["pictured"] = picture != nil

        // A snapshot: the card is short-lived and sized once. Its tooltip is empty with this card on, so the meeting is said here.
        let meeting = Meetings.shows(on: tab, in: browser) ? browser.windowTools.meetings.next?.label : nil
        let card = PinPreviewCard(tab: tab, unread: Self.glance(tab), picture: picture, meeting: meeting)
        let host = NSHostingView(rootView: card.environment(\.searchMotion, browser.prefs.motion))
        host.sizingOptions = [.intrinsicContentSize]
        let size = host.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.appearance = window.appearance

        // Beside the square, on the page's side of it, its top in line with
        // the square's; kept on the screen.
        // The anchor may sit in another window (the peek list's own panel),
        // so it is converted through its own.
        let onScreen = square.window.map { $0.convertToScreen(square.convert(square.bounds, to: nil)) } ?? .zero
        let pageOnRight = onScreen.midX < window.frame.midX
        var origin = NSPoint(x: pageOnRight ? onScreen.maxX + 10 : onScreen.minX - 10 - size.width,
                             y: onScreen.maxY - size.height + 4)
        if let visible = window.screen?.visibleFrame {
            origin.y = max(visible.minY + 4, min(origin.y, visible.maxY - size.height - 4))
            origin.x = max(visible.minX + 4, min(origin.x, visible.maxX - size.width - 4))
        }
        panel.setFrameOrigin(origin)
        panel.alphaValue = 0
        window.addChildWindow(panel, ordered: .above)
        if browser.prefs.motion.reduced {
            panel.alphaValue = 1
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
        self.panel = panel

        // Away at any click or key, and as Search goes to the back — save a
        // press on a corner speaker, which is the tab's own button: the card
        // is a glance the pointer hasn't left, not a menu the press dismisses.
        monitor = input?.publisher(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel])
            .sink { [weak self, weak speakers = browser.popovers.speakers] event in
                if Self.dismisses(event.value, overSpeaker: speakers?.hovered.isEmpty == false) {
                    self?.hide()
                }
            }
        resign = input?.deactivations.sink { [weak self] in self?.hide() }
    }

    /// Whether a local event takes a shown card away. The monitor hands it
    /// only the press, key and scroll kinds; a left press on a corner
    /// speaker is the tab's own button, and the pointer is still on the tab,
    /// so it leaves the glance up.
    static func dismisses(_ event: NSEvent, overSpeaker: Bool) -> Bool {
        event.type != .leftMouseDown || !overSpeaker
    }

    /// Whether a card hanging from `from` is the one that goes with `window`.
    static func hangs(from: NSWindow?, in window: NSWindow) -> Bool { from === window }

    /// Away only the card that hangs from `window` (a peek list closing),
    /// shown or waiting; a column row's card is left alone.
    func hide(ifIn window: NSWindow) {
        if Self.hangs(from: pendingFrom, in: window) {
            waiting = nil
            picture = nil
        }
        if Self.hangs(from: shownFrom, in: window) { close() }
    }

    func hide() {
        leaving = nil
        waiting = nil
        picture = nil
        close()
    }

    private func close() {
        monitor = nil
        resign = nil
        shownTab = nil
        shownFrom = nil
        guard let panel else { return }
        self.panel = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// What the pin's page says is waiting, awake: asleep, the title it last
    /// had may be long out of date (as Tab.unread).
    static func glance(_ tab: Tab) -> String? {
        tab.asleep ? nil : Glance.unread(title: tab.title, host: tab.pageAddress?.host())
    }
}

/// The card: the page's picture when there is one, then its title, and
/// what is waiting.
struct PinPreviewCard: View {
    let tab: Tab
    let unread: String?
    let picture: NSImage?
    /// The next meeting on a calendar pin ("Team sync, in 5 min"), if one shows.
    var meeting: String? = nil

    static let width: CGFloat = 260

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let picture {
                Image(nsImage: picture)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: Self.width, height: Self.width * 0.62, alignment: .top)
                    .clipped()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(tab.title.isEmpty ? tab.label : tab.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let meeting {
                    Label(meeting, systemImage: "calendar")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let host = tab.pageAddress.map(SiteCard.site) {
                        Text(host).lineLimit(1)
                    }
                    if let unread {
                        Text("·")
                        Text("\(unread) unread").foregroundStyle(Palette.ink)
                    } else if tab.asleep {
                        Text("·")
                        Text("Asleep")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(width: Self.width, alignment: .leading)
        }
        .background(Palette.ground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
        .padding(1)
    }
}
