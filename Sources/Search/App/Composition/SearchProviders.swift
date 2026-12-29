/// A page search and an address search each have a cancellation scope.
/// Construct both for the new window, even when it has the same profile.
@MainActor
struct SearchProviders {
    var address: () -> any AddressSearching
    var find: () -> any PageFinding
    let otherDevices: (String) -> [Suggestion]
}
