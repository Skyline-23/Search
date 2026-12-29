import Foundation

/// Start at the home space when spaces are off, even if it has been
/// reordered. With spaces on, a restored record may override this choice.
enum WindowStart {
    static func space(in ids: [UUID], usesSpaces: Bool, home: @autoclosure () -> UUID) -> UUID {
        if usesSpaces { return ids.first ?? Space.firstID }
        let preferred = home()
        return ids.contains(preferred) ? preferred : ids.first ?? preferred
    }
}
