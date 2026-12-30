import AppKit
import Combine

/// What is typed in a window's field and what answers it (`Browser.typing`):
/// the field and its list watch it, and nothing else has to.
@MainActor
final class FieldState: ObservableObject {
    /// The address field hands the keyboard to the first or last home tile
    /// in this window. A later new tab must not replay an earlier request.
    enum TileEdge { case first, last }
    private let tileRequests = PassthroughSubject<TileEdge, Never>()
    var tileFocus: AnyPublisher<TileEdge, Never> { tileRequests.eraseToAnyPublisher() }
    func focusTile(_ edge: TileEdge) { tileRequests.send(edge) }

    @Published var typed = ""
    @Published var offers: [Suggestion] = []
    @Published var ending: String?
    @Published var picked: Int?
    /// The row was picked by what was typed (Arc-style tab popup), not by
    /// the arrow keys: Return takes it, and the field keeps what was typed.
    @Published var pickedByTyping = false
    @Published var siteOffer: SearchSite?

    /// A field may be replaced while its old view is still fading out.
    /// Keep the editor identity with the window whose input it controls.
    weak var shown: AddressField.Field?
    let worker: any AddressSearching
    let query = AddressQuery()
    let tabQuery = AddressQuery()
    var fieldResults: AnyCancellable?
    var tabResults: AnyCancellable?
    /// When the field was last asked for the keys and hasn't taken them yet.
    var focusAsked: CFTimeInterval?
    /// What was typed in that moment, for the field once it has the keys.
    var heldKeys: [NSEvent] = []
    /// What was typed into ⌘T's field when it was put away without opening
    /// anything: Escape, a click outside, ⌘W or ⌘T again.
    var draft = ""
    /// Typed over a private page: only another private page gets it back.
    var draftIsPrivate = false
    /// The tab last in front is private, and so is what is in the field.
    /// Kept, as that tab may be out of the row by the time another is in
    /// front: nothing is, for a moment, when a window's only tab moves away.
    var wordsArePrivate = false
    /// True from ⌘K raising the switcher until ⌘ is let go of; false when it
    /// was raised with ⌘ up.
    var summonHeld = false
    /// Asks the engine for the words it would suggest, when Settings ›
    /// General › Suggestions from your search engine is on and these words
    /// may leave the Mac (EngineSuggest.sendable). What it said for the
    /// words before stays, those that still fit, until it answers these:
    /// rows that came and went with every key would be a list nobody could
    /// read.
    let suggester = EngineSuggester()
    var engineAnswer: AnyCancellable?
    /// The engine's last words, and what they answered.
    var engineWords: (asked: String, words: [String]) = ("", [])
    var pastSearches: (template: String, version: History.ListVersion, words: [String])?

    init(worker: any AddressSearching) { self.worker = worker }
}
