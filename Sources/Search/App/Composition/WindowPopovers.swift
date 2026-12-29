/// One of each transient surface per application. Moving the pointer
/// between windows can reuse a panel, without sharing it with another
/// application or monitoring its input.
@MainActor
final class WindowPopovers {
    private let input: WindowInput?
    private(set) lazy var menus = OpenMenus(tracking: input?.menuTracking)
    private(set) lazy var speakers = TabSpeakers()
    private(set) lazy var folderPeek = FolderPeek(input: input)
    private(set) lazy var pinPreview = PinPreview(input: input)
    private(set) lazy var spaceTip = SpaceTip(input: input, motion: motion)

    private var look: SpaceLookPopover?
    var spaceLook: SpaceLookPopover {
        if let look { return look }
        let presenter = SpaceLookPopover(input: input)
        look = presenter
        return presenter
    }

    private var cards: SiteCardPanel?
    var siteCard: SiteCardPanel {
        if let cards { return cards }
        let presenter = SiteCardPanel(input: input)
        cards = presenter
        return presenter
    }

    private var offers: TabOffersPanel?
    var tabOffers: TabOffersPanel {
        if let offers { return offers }
        let presenter = TabOffersPanel()
        offers = presenter
        return presenter
    }

    private var presentedDownloads: DownloadsFloat?
    var downloads: DownloadsFloat {
        if let presentedDownloads { return presentedDownloads }
        let presenter = DownloadsFloat(input: input, motion: motion)
        presentedDownloads = presenter
        return presenter
    }

    func close(in browser: Browser) {
        browser.tabEditor.retire()
        look?.hide(for: browser)
        cards?.hide(for: browser)
        offers?.hide(for: browser)
        presentedDownloads?.hide(for: browser)
    }

    private let motion: Motion

    init(input: WindowInput?, motion: Motion) {
        self.motion = motion
        self.input = input
    }
}
