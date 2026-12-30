/// The complete list of settings understood by folder sync. The raw
/// strings are the existing file format, independent of any Mac preference.
package enum FolderSetting: String, CaseIterable, Sendable {
    case look
    case glyph
    case engine = "search.engine"
    case customEngine = "search.custom"
    case customSuggest = "search.customSuggest"
    case engineSuggests = "search.suggest"
    case keywords = "search.keywords"
    case usesSpaces = "spaces"
    case listsPins = "pins.list"
    case pinsGoHome = "pins.home"
    case tabLife = "tabs.close.after"
    case newTabPlace = "tabs.newPlace"
    case showsTabShortcuts = "tabs.shortcuts"
    case shielded = "shield"
    case removesClickIDs = "privacy.clickIDs"
    case sendsPrivacySignal = "privacy.gpc"
    case bookmarksBar = "bookmarks.bar"
    case bookmarksInSidebar = "bookmarks.side"
    case confirmsQuit = "quit.confirm"

    package var item: String { "set:" + rawValue }

    /// A Mac that has never chosen an icon style must keep its last
    /// agreement when the built-in default changes.
    package var keepsAgreementUntilChosen: Bool { self == .glyph }

    /// Older Macs still read this switch. Current Macs always send it,
    /// but only a test world may accept a peer's old off value.
    package func acceptsChange(includingRetired: Bool) -> Bool {
        self != .pinsGoHome || includingRetired
    }
}
