/// One application's UI draws. Rows use this small counter without
/// resolving the automation server or scanning the other windows.
@MainActor
final class ViewDraws {
    let enabled: Bool
    var bodies: [String: Int] = [:]

    init(enabled: Bool) { self.enabled = enabled }

    func count(_ name: String) {
        if enabled { bodies[name, default: 0] += 1 }
    }
}
