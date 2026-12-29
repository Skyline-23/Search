/// Windows can request suggestions without discovering the sync engine.
@MainActor
protocol DeviceSuggestions {
    func offers(for typed: String) -> [Suggestion]
}

/// A page search and an address search each have a cancellation scope.
/// Construct both for the new window, even when it has the same profile.
@MainActor
protocol SearchProviders: DeviceSuggestions {
    func address() -> any AddressSearching
    func find() -> any PageFinding
}

extension SearchProviders {
    func address() -> any AddressSearching { AddressWorker() }
    func find() -> any PageFinding { PageFind() }
}
