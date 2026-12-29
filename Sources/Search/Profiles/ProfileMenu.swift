import Combine
import SwiftUI

// MARK: - the switcher

/// The profile this window is in, as a letter in a circle: beside the
/// space's icon, only once there is more than one profile. A click opens
/// the list; choosing another brings its window, as in Chrome.
struct ProfileBadge: View {
    /// Its width in the row across the top.
    static let width: CGFloat = 26

    @ObservedObject var browser: Browser
    @ObservedObject var profiles: Profiles
    @State private var hovering = false

    init(browser: Browser) {
        self.browser = browser
        profiles = browser.profileStores.profiles
    }

    private var name: String { profiles.profile(browser.profileID).name }

    var body: some View {
        Button { ProfileMenu.show(for: browser) } label: {
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(hovering ? Palette.ink : Palette.muted)
                .frame(width: 17, height: 17)
                .background(Circle().strokeBorder(hovering ? Palette.ink.opacity(0.5) : Palette.muted.opacity(0.6), lineWidth: 1.2))
                .frame(width: Self.width, height: Self.width)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hovering ? Palette.hover : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Profile: \(name)")
        .accessibilityLabel("Profile \(name)")
        .animation(browser.prefs.motion.quick, value: hovering)
    }
}

/// The badge's menu: every profile, this window's checked, then New Profile…
/// and Manage Profiles….
@MainActor
enum ProfileMenu {
    private final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }
    private static var actions: [Action] = []

    private static func item(_ title: String, checked: Bool = false, _ run: @escaping () -> Void) -> NSMenuItem {
        let action = Action(run)
        actions.append(action)
        let item = NSMenuItem(title: title, action: #selector(Action.fire), keyEquivalent: "")
        item.target = action
        item.state = checked ? .on : .off
        return item
    }

    /// Its items, for the badge's menu and the dot's.
    static func items(for browser: Browser) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        let current = browser.profileID
        for profile in browser.profileStores.profiles.list {
            items.append(item(profile.name, checked: profile.id == current) {
                if profile.id != current { browser.windows.open(profile: profile.id) }
            })
        }
        items.append(.separator())
        items.append(item("New Profile…") { [windows = browser.windows] in askNew(in: windows) })
        items.append(item("Manage Profiles…") { [weak browser] in
            if let browser { manage(in: browser) }
        })
        return items
    }

    static func show(for browser: Browser) {
        actions = []
        let menu = NSMenu()
        for entry in items(for: browser) { menu.addItem(entry) }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// Settings › Spaces & Pins, where profiles are ordered, renamed and deleted.
    static func manage(in browser: Browser) {
        if let open = browser.pageTab(.settings) { browser.tabSettings.queries.removeValue(forKey: open.id) }
        browser.settingsPage = .spaces
        browser.tuning = true
    }

    /// Its name, then a window of its own.
    static func askNew(in windows: Browsers) {
        let questions = windows.questions
        let choice = questions.name("New Profile", detail: windows.mergesProfiles
                                       ? "A separate set of spaces with its own sign-ins, history and bookmarks."
                                       : "A separate set of spaces with its own sign-ins, history and bookmarks, in a window of its own.",
                                    placeholder: "Work", confirm: "Create")
        questions.replies.observe(choice) { answer in
            answer.sink { name in
                let made = windows.directory.profiles.add(named: name)
                windows.open(profile: made.id)
            }
        }
    }
}
