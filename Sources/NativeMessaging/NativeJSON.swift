import Foundation

/// Native hosts and WebKit expose untyped Foundation trees. Rebuild their
/// containers as value types before crossing an executor boundary. Preserve
/// NSNumber so booleans, integers and decimals keep their JSON representation.
package enum NativeJSON {
    static func decode(_ data: Data) throws -> any Sendable {
        try snapshot(JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    package static func snapshot(_ value: Any) throws -> any Sendable {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number
        case is NSNull: return NSNull()
        case let object as [String: Any]: return try object.mapValues(snapshot)
        case let list as [Any]: return try list.map(snapshot)
        default: throw CocoaError(.propertyListReadCorrupt)
        }
    }
}
