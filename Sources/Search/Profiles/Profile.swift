import Foundation

// Profiles: whole separate browsers in one app, as in Chrome, Safari and
// Arc. A profile holds its own spaces (and so their tabs, pins and groups),
// its own cookies, sign-ins and site storage, its own history and its own
// bookmarks. A window belongs to one profile for its whole life, as in
// Chrome and Safari: its column shows that profile's spaces and nothing of
// any other's — not their dots, not ⌃1–⌃9, not ⌃Tab, not Move to Space,
// not the history the field offers. With Settings › Profiles in one window
// on, the windows of several profiles take turns in one place instead, and
// the space's menu, ⌃1–⌃9 and the swipe reach every profile's spaces (see
// OneWindow.swift); each window still holds its own profile's alone.
//
// There is always one, "Personal": everything there was before profiles,
// left where it was — the same store, files and spaces — so nobody's data
// moves. Until a second one is made in Settings › Tabs › Profiles, nothing
// about profiles shows anywhere.
//
// Extensions share one controller until separate extensions are chosen.
// Each opened profile then loads just its own enabled extensions.
// Shared by every profile: settings and passwords in the keychain (as
// Safari's profiles share theirs), and the icons of sites. Each has its own
// downloads list and downloads button (DownloadDirectory, Fetches.gauge), and each but
// Personal may have a folder of its own for them (Settings › General › Save
// to). Never synced anywhere.

struct Profile: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    /// Its first space: what a window of the profile shows with spaces
    /// off. Any space can be deleted while the profile keeps another; the
    /// home's going makes the next one in the order the home (Personal's
    /// too, kept in profiles.json; an older Search reads the first back).
    var home: UUID
    /// Where its downloads land, when not Personal's folder (Settings'
    /// own, prefs.downloads). Never set for Personal; a space's own
    /// folder still comes first.
    var downloads: String? = nil

    static let personalID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1") ?? UUID()
    var isPersonal: Bool { id == Profile.personalID }
    static let personal = Profile(id: personalID, name: "Personal", home: Space.firstID)
}
