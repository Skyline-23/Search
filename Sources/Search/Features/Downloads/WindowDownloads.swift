import WebKit

/// In-flight downloads are scoped to this window. Their completed history
/// follows the profile.
@MainActor
final class WindowDownloads {
    /// Where and when the pointer last went down in this window, in the
    /// top-left points SwiftUI's frames are in (ContentView.watchKeys): where
    /// a download's flight sets off from (DownloadFlight.swift).
    var lastPress: (at: CGPoint, time: CFTimeInterval)?
    /// The names extensions asked their downloads to be saved under.
    var names: [URL: String] = [:]
    /// Files a page made itself, on their way through Search's own temporary
    /// folder (see Browser.staging).
    var staged: [ObjectIdentifier: URL] = [:]
    /// The page each view last loaded again after WebKit handed it an empty
    /// answer (see decidePolicyFor response), so it is asked for only once.
    var emptyAnswerRetried: [ObjectIdentifier: URL] = [:]
    /// Downloads still under way. See `keep(_:)`.
    var active: [WKDownload] = []
    /// Downloads from private tabs, which the Downloads list never shows.
    var unlisted: Set<ObjectIdentifier> = []
}
