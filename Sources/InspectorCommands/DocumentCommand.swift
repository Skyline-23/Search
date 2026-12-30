import Foundation

/// Element identifiers belong to one document. A reload can keep the URL
/// and a redirect can update it before the next document event arrives.
package struct DocumentCommand<Action> {
    private let action: Action
    private let revision: Int
    private let address: URL?

    package init(_ action: Action, revision: Int, address: URL?) {
        self.action = action
        self.revision = revision
        self.address = address
    }

    package func resolve(revision: Int, address: URL?) -> Action? {
        guard revision == self.revision, address == self.address else { return nil }
        return action
    }
}
