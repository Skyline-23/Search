import SwiftUI

/// Settings › Spaces & Pins, under Send links to a space: each site and its
/// space, a line to add one, and where everything else from other apps goes.
struct SpaceRouteList: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var profiles: Profiles
    let directory: ProfileDirectory
    @State private var typed = ""
    @State private var chosen: UUID?

    var body: some View {
        let choices = directory.rows.all.map { space in
            (id: space.id, name: profiles.several ? "\(profiles.profile(space.profileID).name) › \(space.name)" : space.name)
        }
        ForEach(prefs.spaceRoutes) { route in
            Rule()
            Line(route.site, choices.first { $0.id == route.space }.map { "Opens in \($0.name)" }
                 ?? "Its space is gone, so links open as usual") {
                Button("Remove") { prefs.removeSpaceRoute(route.site) }.buttonStyle(PillStyle())
            }
        }
        Rule()
        HStack(spacing: 10) {
            TextField("notion.so", text: $typed)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Palette.wash, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .onSubmit(add)
            Picker("Space", selection: Binding(get: { chosen ?? choices.first?.id }, set: { chosen = $0 })) {
                ForEach(choices, id: \.id) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            Button("Add", action: add).buttonStyle(PillStyle())
                .disabled(SpaceRoutes.site(typed) == nil)
                .opacity(SpaceRoutes.site(typed) == nil ? 0.5 : 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        Rule()
        Line("Everything else", "Default space for links that match no site") {
            // A deleted space shows as Current space, which is where links go then.
            Picker("Everything else", selection: Binding(
                get: { prefs.spaceForOtherLinks.flatMap { id in choices.contains { $0.id == id } ? id : nil } },
                set: { prefs.spaceForOtherLinks = $0 })) {
                Text("Current space").tag(UUID?.none)
                Divider()
                ForEach(choices, id: \.id) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
    }

    private func add() {
        guard let site = SpaceRoutes.site(typed), let space = chosen ?? directory.rows.all.first?.id else { return }
        prefs.setSpaceRoute(site, to: space)
        typed = ""
    }
}
