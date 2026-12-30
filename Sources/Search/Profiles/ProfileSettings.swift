import Combine
import SwiftUI

// MARK: - Settings

/// Settings › Spaces & Pins: once there is more than one profile, each
/// with its spaces, arrows to move it, Open, Rename… and Delete…, under the
/// Profiles row. The order is the one profiles keep everywhere else.
struct ProfileList: View {
    @ObservedObject var browser: Browser
    @ObservedObject var profiles: Profiles

    init(browser: Browser) {
        self.browser = browser
        profiles = browser.profileStores.profiles
    }

    var body: some View {
        if profiles.several {
            ForEach(Array(profiles.list.enumerated()), id: \.element.id) { index, profile in
                Rule()
                ProfilesSettings.Row(windows: browser.windows, profiles: profiles, profile: profile,
                                     current: profile.id == browser.profileID,
                                     spaces: browser.directory.rows.spaces(for: profile.id).map(\.name),
                                     index: index, count: profiles.list.count)
            }
        }
    }
}

struct OrderButtons: View {
    let name: String
    let index: Int
    let count: Int
    let move: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            OrderButton(symbol: "chevron.up", label: "Move \(name) up", enabled: index > 0, step: -1, move: move)
            OrderButton(symbol: "chevron.down", label: "Move \(name) down", enabled: index + 1 < count, step: 1, move: move)
        }
    }
}

/// One arrow: a wash under the pointer and a small press, ruined by neither
/// when it is the one that can't be used.
private struct OrderButton: View {
    @Environment(\.searchMotion) private var uiMotion
    let symbol: String
    let label: String
    let enabled: Bool
    let step: Int
    let move: (Int) -> Void
    @State private var hovering = false

    var body: some View {
        Button { move(step) } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(enabled && hovering ? Palette.ink : Palette.muted)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(enabled && hovering ? Palette.hover : .clear)
                )
        }
        .buttonStyle(OrderPress())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .onHover { hovering = $0 }
        .animation(uiMotion.quick, value: hovering)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct OrderPress: ButtonStyle {
    @Environment(\.searchMotion) private var uiMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(uiMotion.quick, value: configuration.isPressed)
    }
}

/// Profiles in a card of its own.
struct ProfilesSettings: View {
    @ObservedObject var browser: Browser

    var body: some View {
        Card {
            Line("Profiles", "Separate sets of spaces, each with its own sign-ins, history and bookmarks, in windows of their own. Passwords and settings are shared. Extensions can be kept separate.") {
                Button("New Profile…") { ProfileMenu.askNew(in: browser.windows) }.buttonStyle(PillStyle())
            }
            ProfileList(browser: browser)
        }
    }

    struct Row: View {
        let windows: Browsers
        let profiles: Profiles
        let profile: Profile
        let current: Bool
        let spaces: [String]
        let index: Int
        let count: Int

        var body: some View {
            Line(profile.name + (current ? " — this window" : ""), spaces.joined(separator: ", ")) {
                HStack(spacing: 6) {
                    if count > 1 {
                        OrderButtons(name: profile.name, index: index, count: count) { step in
                            profiles.move(profile.id, by: step)
                        }
                    }
                    if !current { Button("Open") { windows.open(profile: profile.id) }.buttonStyle(PillStyle()) }
                    Button("Rename…") {
                        let questions = windows.questions
                        let choice = questions.name("Rename Profile", placeholder: profile.name, initial: profile.name, confirm: "Rename")
                        questions.replies.observe(choice) { answer in
                            answer.sink {
                                profiles.rename(profile.id, to: $0)
                            }
                        }
                    }
                    .buttonStyle(PillStyle())
                    if !profile.isPersonal {
                        Button("Delete…") {
                            let questions = windows.questions
                            let choice = questions.sure("Delete “\(profile.name)”?",
                                                        detail: "Its windows close, its spaces go with their tabs and pins, and its cookies, sign-ins, history and bookmarks are erased from this Mac.",
                                                        confirm: "Delete", returnCancels: true)
                            questions.replies.observe(choice) { answer in
                                answer.sink {
                                    profiles.delete(profile.id)
                                }
                            }
                        }
                        .buttonStyle(PillStyle(tint: .red))
                    }
                }
            }
        }
    }
}
