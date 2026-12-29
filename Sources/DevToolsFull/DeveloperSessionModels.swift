/// A panel survives switching tools and moving the dock. No panel should
/// outlive its inspection in a registry waiting for another page to open.
@MainActor
final class DeveloperSessionModels {
    private struct Open {
        var issues: DeveloperIssuesModel?
        var metrics: DeveloperLiveMetricsModel?
        var tabs: DeveloperSourceTabs?
        var search: DeveloperSourcesSearchModel?
        var css: DeveloperCSSOverviewModel?
        var quickSource: DeveloperQuickSource?
        var history: DeveloperPerformanceHistoryStore?
    }

    private var open: Open? = Open()

    private func reuse<Model>(_ key: WritableKeyPath<Open, Model?>, _ make: () -> Model) -> Model {
        if let existing = open?[keyPath: key] { return existing }
        let model = make()
        // A final SwiftUI draw after close can read a transient model.
        open?[keyPath: key] = model
        return model
    }

    var history: DeveloperPerformanceHistoryStore { reuse(\.history) { DeveloperPerformanceHistoryStore() } }

    func quickSource(choices: SourceFormattingChoices) -> DeveloperQuickSource {
        reuse(\.quickSource) { DeveloperQuickSource(choices: choices) }
    }

    func css(for session: DeveloperToolsSession) -> DeveloperCSSOverviewModel {
        reuse(\.css) { DeveloperCSSOverviewModel(session: session) }
    }

    func search(for session: DeveloperToolsSession) -> DeveloperSourcesSearchModel {
        reuse(\.search) { DeveloperSourcesSearchModel(session: session) }
    }

    func tabs(for session: DeveloperToolsSession) -> DeveloperSourceTabs {
        reuse(\.tabs) { DeveloperSourceTabs(session: session) }
    }

    func issues(for session: DeveloperToolsSession) -> DeveloperIssuesModel {
        reuse(\.issues) { DeveloperIssuesModel(session: session) }
    }

    func metrics(for session: DeveloperToolsSession) -> DeveloperLiveMetricsModel {
        reuse(\.metrics) { DeveloperLiveMetricsModel(session: session) }
    }

    var activeMetrics: DeveloperLiveMetricsModel? { open?.metrics }
    func navigated() { open?.issues?.navigated() }

    func close() {
        let used = open
        open = nil
        used?.issues?.close()
        used?.metrics?.detach()
        used?.search?.clear()
    }
}

extension DeveloperToolsSession {
    var sourceTabs: DeveloperSourceTabs { models.tabs(for: self) }
    var sourceSearch: DeveloperSourcesSearchModel { models.search(for: self) }
    var issueList: DeveloperIssuesModel { models.issues(for: self) }
    var liveMetrics: DeveloperLiveMetricsModel { models.metrics(for: self) }
    var cssOverview: DeveloperCSSOverviewModel { models.css(for: self) }
}
