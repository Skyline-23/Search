import Combine

/// The theme and customizations are common to all pages of this app.
/// Rendering an article only calls the article renderer.
@MainActor
struct PageDisplay {
    let appearance: Dusk
    let styles: SiteStyles
    let scripts: UserScripts
    var icons: Favicons
    var articles: any ArticleRendering
    var titleModel: any TabTitleModel
    var titleDelay: Duration
    var power: any PagePower
    var mediaActivity: ProcessActivity
    var contrast: AnyPublisher<Bool, Never>
}
