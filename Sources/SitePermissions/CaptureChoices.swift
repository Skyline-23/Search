import Foundation
import WebKit

/// The existing answers, kept separately for each kind of request.
@MainActor
package final class CaptureChoices {
    private let settings: UserDefaults

    package init(settings: UserDefaults) { self.settings = settings }

    package enum Kind: CaseIterable, Identifiable {
        case camera, microphone, cameraAndMicrophone, location, notifications
        package var id: Self { self }
        package var title: String {
            switch self {
            case .camera: return "Camera"
            case .microphone: return "Microphone"
            case .cameraAndMicrophone: return "Camera and microphone together"
            case .location: return "Location"
            case .notifications: return "Notifications"
            }
        }
        package var suffix: String {
            switch self {
            case .camera: return "\(WKMediaCaptureType.camera.rawValue)"
            case .microphone: return "\(WKMediaCaptureType.microphone.rawValue)"
            case .cameraAndMicrophone: return "\(WKMediaCaptureType.cameraAndMicrophone.rawValue)"
            case .location: return "location"
            case .notifications: return "notifications"
            }
        }
        package var media: Bool { self == .camera || self == .microphone || self == .cameraAndMicrophone }
    }

    /// Media requests historically used WebKit's port, which can include a
    /// default port. Preserve both spellings when a choice is edited.
    static func keys(_ kind: Kind, origin: String) -> [String] {
        let original = "capture.\(origin)|\(kind.suffix)"
        guard kind.media, var parts = URLComponents(string: origin),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return [original] }
        let standardPort = scheme == "https" ? 443 : 80
        guard parts.port == nil || parts.port == standardPort else { return [original] }
        parts.port = nil
        guard let withoutPort = parts.string else { return [original] }
        parts.port = standardPort
        guard let withPort = parts.string else { return [original] }
        return ["capture.\(withoutPort)|\(kind.suffix)", "capture.\(withPort)|\(kind.suffix)"]
    }

    package enum Choice: Equatable {
        case ask, allow, refuse, different
        package var title: String {
            switch self {
            case .ask: return "Ask"
            case .allow: return "Allow"
            case .refuse: return "Refuse"
            case .different: return "Different"
            }
        }
    }

    func hasRefusal(_ kind: Kind, origin: String) -> Bool {
        Self.keys(kind, origin: origin).contains { (settings.object(forKey: $0) as? Bool) == false }
    }

    /// Default-port spellings name the same origin; a refusal wins conflicts.
    package func mediaDecision(_ kind: Kind, origin: String) -> Bool? {
        let answers = Self.keys(kind, origin: origin).compactMap { settings.object(forKey: $0) as? Bool }
        if answers.contains(false) { return false }
        return answers.contains(true) ? true : nil
    }

    package func combinedBlocked(origin: String) -> Bool {
        hasRefusal(.camera, origin: origin) || hasRefusal(.microphone, origin: origin)
    }

    package func combinedAllowed(origin: String) -> Bool {
        choice(.camera, origin: origin) == .allow &&
        choice(.microphone, origin: origin) == .allow
    }

    package func choice(_ kind: Kind, origin: String) -> Choice {
        let allKeys = Self.keys(kind, origin: origin)
        let saved = allKeys.compactMap { settings.object(forKey: $0) as? Bool }
        guard !saved.isEmpty else { return .ask }
        if Set(saved).count > 1 { return .different }
        return saved[0] ? .allow : .refuse
    }

    package static var listedKinds: [Kind] { [.camera, .microphone, .location, .notifications] }

    package struct Saved: Identifiable {
        package let origin: String
        package let kind: Kind
        package let choice: Choice
        package let alternativeSpelling: Bool
        package var id: String { "\(origin)|\(kind.suffix)" }
    }

    package func saved() -> [Saved] {
        var entries: [String: Saved] = [:]
        for key in settings.dictionaryRepresentation().keys where key.hasPrefix("capture.") {
            guard let split = key.lastIndex(of: "|"),
                  let kind = Self.listedKinds.first(where: { $0.suffix == key[key.index(after: split)...] })
            else { continue }
            var origin = String(key[..<split].dropFirst("capture.".count))
            guard !origin.isEmpty else { continue }
            var alternative = false
            if var parts = URLComponents(string: origin),
               (parts.scheme?.lowercased() == "https" && parts.port == 443) ||
               (parts.scheme?.lowercased() == "http" && parts.port == 80) {
                if kind.media {
                    parts.port = nil
                    origin = parts.string ?? origin
                } else {
                    alternative = true
                }
            }
            let answer = choice(kind, origin: origin)
            guard answer != .ask else { continue }
            let entry = Saved(origin: origin, kind: kind, choice: answer, alternativeSpelling: alternative)
            entries[entry.id] = entry
        }
        return entries.values.sorted { $0.id < $1.id }
    }

    // Invalidate a queued question if the user changes its setting before it
    // can be shown. The stored answer format remains unchanged.
    private var revisions: [String: UInt] = [:]
    package func revision(for key: String) -> UInt { revisions[key, default: 0] }

    @discardableResult
    package func set(_ value: Bool?, for kind: Kind, origin: String) -> Set<String> {
        var changed = Set(Self.keys(kind, origin: origin))
        if kind == .cameraAndMicrophone {
            changed.formUnion(Self.keys(.camera, origin: origin))
            changed.formUnion(Self.keys(.microphone, origin: origin))
        }
        for key in changed {
            if let value { settings.set(value, forKey: key) }
            else { settings.removeObject(forKey: key) }
        }
        var invalidated = changed
        if kind == .camera || kind == .microphone {
            invalidated.formUnion(Self.keys(.cameraAndMicrophone, origin: origin))
        }
        for key in invalidated { revisions[key, default: 0] &+= 1 }
        return invalidated
    }
}
