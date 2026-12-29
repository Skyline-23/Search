import SwiftUI

private struct TabShortcutNumbers: EnvironmentKey {
    static let defaultValue: [UUID: Int] = [:]
}

private struct SwappedNumberKeys: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var swappedNumberKeys: Bool {
        get { self[SwappedNumberKeys.self] }
        set { self[SwappedNumberKeys.self] = newValue }
    }

    var tabShortcutNumbers: [UUID: Int] {
        get { self[TabShortcutNumbers.self] }
        set { self[TabShortcutNumbers.self] = newValue }
    }
}

struct TabShortcutNumber: View {
    @Environment(\.swappedNumberKeys) private var swapped
    let number: Int
    /// A space's number (idea 1451), on the other key from the tabs'.
    var space = false

    var body: some View {
        Text(String(number))
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Palette.ink.opacity(0.65))
            .frame(width: 15, height: 15)
            .allowsHitTesting(false)
            .accessibilityLabel("\(swapped != space ? "Control" : "Command") \(number)")
    }
}
