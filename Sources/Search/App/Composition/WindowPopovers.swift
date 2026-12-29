/// One of each transient surface per application. Moving the pointer
/// between windows can reuse a panel, without sharing it with another
/// application or monitoring its input.
@MainActor
final class WindowPopovers {
    private let input: WindowInput?
    private(set) lazy var speakers = TabSpeakers()
    private(set) lazy var folderPeek = FolderPeek(input: input)
    private(set) lazy var pinPreview = PinPreview(input: input)
    private(set) lazy var spaceTip = SpaceTip(input: input)

    private var presentedDownloads: DownloadsFloat?
    var downloads: DownloadsFloat {
        if let presentedDownloads { return presentedDownloads }
        let presenter = DownloadsFloat(input: input)
        presentedDownloads = presenter
        return presenter
    }

    func close(in browser: Browser) {
        presentedDownloads?.hide(for: browser)
    }

    init(input: WindowInput?) {
        self.input = input
    }
}
