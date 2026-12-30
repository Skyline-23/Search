import Foundation

/// Window-local lookup for a stable row. No references to pages are held.
/// Another space's tabs count for the switcher but never for the selected
/// page. A shared pin can have a place in more than one row.
public struct TabDirectory: Sendable {
    public let revision = UUID()
    private let visible: [UUID: Int]
    private let parked: Set<UUID>

    public init(row: some Sequence<UUID>, parked: some Sequence<UUID>) {
        var positions = [UUID: Int](minimumCapacity: row.underestimatedCount)
        for (offset, id) in row.enumerated() where positions[id] == nil { positions[id] = offset }
        visible = positions
        self.parked = Set(parked)
    }

    public func position(of id: UUID) -> Int? { visible[id] }
    public func contains(_ id: UUID) -> Bool { visible[id] != nil || parked.contains(id) }
}
