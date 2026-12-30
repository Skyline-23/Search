import SwiftUI

/// Find on Page's words, its two switches and what the page last answered
/// (`Browser.findSession.state`): the find bar watches it, and nothing else has to.
@MainActor
final class FindState: ObservableObject {
    @Published var needle = ""
    @Published var matchCase = false
    @Published var wholeWords = false
    @Published var missed = false
    @Published var focus = 0
    @Published var result: PageFind.Result?
}

/// Looking for a word on the page. A pill in the top corner, the same white and
/// hairline as everything else that floats, and gone the moment it isn't wanted.
struct FindBar: View {
    @ObservedObject var browser: Browser
    var availableWidth: CGFloat? = nil
    var onPillFrame: ((CGRect) -> Void)? = nil
    /// The words and the page's answer, which `browser` doesn't announce.
    @ObservedObject private var seeking: FindState

    init(browser: Browser) {
        self.browser = browser
        seeking = browser.findSession.state
    }

    @FocusState private var focused: Bool

    private var narrow: Bool { availableWidth.map { $0 < 290 } ?? false }
    private var fieldWidth: CGFloat {
        guard let availableWidth else { return 150 }
        return max(40, min(160, availableWidth - (narrow ? 80 : 130)))
    }

    var body: some View {
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                if browser.needle.isEmpty {
                    Text("Find on page")
                        .foregroundStyle(Palette.ink.opacity(0.3))
                }
                TextField("", text: $browser.needle)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Palette.ink)
                    .accessibilityLabel("Find on page")
                    .accessibilityHint("Type text to search this page. Press Return to find the next match.")
                    .focused($focused)
                    .onSubmit { browser.look(forward: FindBar.forward(NSApp.currentEvent)) }
            }
            .font(.system(size: 12.5))
            .frame(width: fieldWidth)

            // "3 of 17", as the page counted it.
            if let status = browser.findStatus {
                Text(status)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(browser.missed ? Color.red.opacity(0.8) : Palette.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel(status)
                    .accessibilityIdentifier("Find result status")
            }

            // A pane too narrow for them keeps Return and ⇧Return instead.
            if !narrow {
                Button { browser.look(forward: false) } label: { step("chevron.up") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous match")
                    .accessibilityHint("Previous Match")
                    .shortcutHelp(browser.shortcuts, "Previous Match", "edit.findPrevious")
                Button { browser.look(forward: true) } label: { step("chevron.down") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next match")
                    .accessibilityHint("Next Match")
                    .shortcutHelp(browser.shortcuts, "Next Match", "edit.findNext")
            }

            Menu {
                Toggle("Match case", isOn: $browser.matchCase)
                    .help("Match uppercase and lowercase letters exactly.")
                Toggle("Whole words", isOn: $browser.wholeWords)
                    .disabled(browser.findResult?.nativeFallback == true && !browser.wholeWords)
                    .help("Match complete words. This option is unavailable for PDF pages.")
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(browser.matchCase || browser.wholeWords ? Palette.ink : Palette.muted)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Search options")
            .accessibilityHint("Choose whether to match case or whole words.")
            .help("Search options")

            Button { browser.closeFind() } label: { step("xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Find on Page")
                .accessibilityHint("Close the find field and clear its selection.")
                .shortcutHelp(browser.shortcuts, "Close the find field and clear its selection.", nil)
        }
        .padding(.leading, narrow ? 10 : 16)
        .padding(.trailing, narrow ? 6 : 8)
        .padding(.vertical, 8)
        .background(Palette.ground, in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                browser.missed ? Color.red.opacity(0.35) : Palette.hairline,
                lineWidth: 1
            )
        )
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("find")) }) {
            onPillFrame?($0)
        }
        .shadow(color: .black.opacity(0.10), radius: 18, y: 5)
        .padding(.top, 12)
        .padding(.trailing, 14)
        .frame(maxWidth: availableWidth == nil ? nil : .infinity,
               maxHeight: availableWidth == nil ? nil : .infinity, alignment: .topTrailing)
        .coordinateSpace(name: "find")
        .animation(browser.prefs.motion.quick, value: browser.missed)
        .onAppear(perform: focus)
        .onChange(of: browser.findFocus) { _, _ in focus() }
    }

    /// Return goes to the next match and ⇧Return to the one before, as in
    /// Safari (#1873): the field's submit doesn't say which, the key that
    /// sent it does.
    static func forward(_ event: NSEvent?) -> Bool {
        !(event?.modifierFlags.contains(.shift) ?? false)
    }

    /// Into the field, and once more a moment later if it didn't take: as
    /// the bar comes in, the field may not be in the window yet, and with
    /// the Mac's keyboard navigation on, the keyboard went to the first
    /// button instead — the back button — until ⌘F was pressed again (#172).
    private func focus() {
        focused = true
        DispatchQueue.main.async {
            if !focused { focused = true }
        }
    }

    private func step(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Palette.muted)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
    }
}
