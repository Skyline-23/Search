import Foundation
@testable import DevToolsFull

/// A delayed read that can still return after cancellation, like uninterruptible disk I/O.
@MainActor
final class PausedFolderRead<Input: Sendable, Output: Sendable>: Sendable {
    private(set) var requests: [Input] = []
    private var pending: [Int: CheckedContinuation<Output, Never>] = [:]
    private(set) var finished = Set<Int>()

    func read(_ request: Input) async -> Output {
        let number = requests.count
        requests.append(request)
        let index = await withCheckedContinuation { pending[number] = $0 }
        finished.insert(number)
        return index
    }

    func complete(_ number: Int, with result: Output) {
        pending.removeValue(forKey: number)?.resume(returning: result)
    }

    func finish(with empty: Output) {
        for key in Array(pending.keys) { complete(key, with: empty) }
    }
}

extension PausedFolderRead: WorkspaceIndexing where Input == WorkspaceScan, Output == WorkspaceIndex {}
extension PausedFolderRead: OverrideIndexing where Input == URL, Output == OverrideIndex {}
