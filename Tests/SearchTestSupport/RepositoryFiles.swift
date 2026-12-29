import Foundation

/// Source and fixture checks use the checkout containing this test target.
/// A test can move with its feature without knowing how deeply it is nested.
enum RepositoryFiles {
    static let tests = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let root = tests.deletingLastPathComponent()
}
