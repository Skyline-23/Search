import Combine

/// Release a page's KVO registration and subscription together. Each
/// registration holds the observed web view weakly.
struct PageObservation<Watch: AnyObject> {
    let watch: Watch
    let updates: AnyCancellable
}
