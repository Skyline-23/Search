import Foundation

/// The feature stays dormant until a page, its settings or the signed
/// update feed first needs it. Opening a regular page needs no engine.
@MainActor
final class PageAssistance {
    let settings: UserDefaults
    private let folder: URL
    private(set) lazy var engine = AIEngine(folder: folder)

    init(settings: UserDefaults, folder: URL) {
        self.settings = settings
        self.folder = folder.appendingPathComponent("AI", isDirectory: true)
    }
}
