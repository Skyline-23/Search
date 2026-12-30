import SwiftUI

// The pieces every panel is made of, so that Settings, History, Downloads,
// Passwords and Bookmarks read as one kind of thing: the same plate, the
// same title with the cross beside it, the same hairline cards with a rule
// between lines, the same field for searching. Built once here; each panel
// only says what goes in it.

/// The plate: a rounded card with a title, a cross, whatever the panel is
/// about, and — when there is one — a foot below a hairline.
struct Plate<Content: View, Foot: View>: View {
    let title: String
    var width: CGFloat = 560
    let close: Button<Label<Text, Image>>
    let content: Content
    let foot: Foot

    init(
        _ title: String,
        width: CGFloat = 560,
        close: Button<Label<Text, Image>>,
        @ViewBuilder content: () -> Content,
        @ViewBuilder foot: () -> Foot
    ) {
        self.title = title
        self.width = width
        self.close = close
        self.content = content()
        self.foot = foot()
    }

    @Environment(\.asTab) private var asTab

    var body: some View {
        if asTab { page } else { card }
    }

    /// In a tab of its own (see InternalPages.swift): the same title and
    /// content down the middle of the page, a little wider than the card on a
    /// large window (OwnPageMetrics). No
    /// card, no shadow, no cross — the tab is what closes.
    private var page: some View {
        GeometryReader { geometry in
            let column = OwnPageMetrics.listWidth(card: width, in: geometry.size.width)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .padding(.top, 44)
                    .padding(.bottom, 20)

                content

                if Foot.self != EmptyView.self {
                    Rectangle().fill(Palette.hairline).frame(height: 1)
                        .padding(.top, 18)
                    foot
                        .padding(.vertical, 14)
                }
                Color.clear.frame(height: 12)
            }
            .padding(.horizontal, 22)
            .frame(maxWidth: column, maxHeight: .infinity, alignment: .topLeading)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 0)
                close.buttonStyle(Door(help: "Done   esc"))
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 14)

            content
                .padding(.horizontal, 22)

            if Foot.self != EmptyView.self {
                Rectangle().fill(Palette.hairline).frame(height: 1)
                    .padding(.top, 18)
                foot
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
            } else {
                Color.clear.frame(height: 20)
            }
        }
        .frame(width: width, alignment: .leading)
        .background(Palette.ground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Palette.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 34, y: 12)
    }
}

extension Plate where Foot == EmptyView {
    init(
        _ title: String,
        width: CGFloat = 560,
        close: Button<Label<Text, Image>>,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title, width: width, close: close, content: content, foot: { EmptyView() })
    }
}

/// A group of lines in one hairline box.
struct Card<Content: View>: View {
    /// Cut at the card's rounded edge. False for a card a row may cross out
    /// of (Settings › Sign-Ins, whose rows never touch the corners).
    var clips = true
    let content: Content

    init(clips: Bool = true, @ViewBuilder content: () -> Content) {
        self.clips = clips
        self.content = content()
    }

    var body: some View {
        let edge = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let card = VStack(spacing: 0) { content }
            .background(Palette.ground, in: edge)
        if clips {
            card
                .clipShape(edge)
                .overlay(edge.strokeBorder(Palette.hairline, lineWidth: 1))
        } else {
            // A row on its way to another card has to draw over the gap
            // between them, where the card's own rounded edge would cut it.
            card.overlay(edge.strokeBorder(Palette.hairline, lineWidth: 1))
        }
    }
}

/// The hairline between two lines of a card, inset like the text unless
/// the card says otherwise (see EnvironmentValues.ruleInset).
struct Rule: View {
    var inset: CGFloat? = nil
    @Environment(\.ruleInset) private var standard
    var body: some View {
        Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, inset ?? standard)
    }
}

private struct RuleInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 14
}

extension EnvironmentValues {
    /// Where a Rule without an inset of its own starts. Settings sets 0, so
    /// every hairline in its cards runs from edge to edge, those drawn by
    /// the lists it borrows from other panels too. A list drawn further in
    /// sets minus its own indent, so its hairlines still reach the edge.
    var ruleInset: CGFloat {
        get { self[RuleInsetKey.self] }
        set { self[RuleInsetKey.self] = newValue }
    }
}

/// One thing to set or do: what it is on the left, the control on the right.
struct Line<Control: View>: View {
    let title: String
    let detail: String?
    let control: Control

    init(_ title: String, _ detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

/// A small heading over a card, for when a panel has more than one.
struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Palette.muted)
            .padding(.leading, 2)
    }
}

/// The field for narrowing a list. The wash, the glass, the caret.
struct Hunt: View {
    @Binding var text: String
    var prompt = "Search"
    var focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.muted)
            ZStack(alignment: .leading) {
                if text.isEmpty {
                    Text(prompt).foregroundStyle(Palette.muted.opacity(0.7))
                }
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Palette.ink)
                    .focused(focus)
            }
            .font(.system(size: 13))
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.faint)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Palette.wash, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// What a panel says when its list is empty.
struct Nothing: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 18)
    }
}

/// An icon label keeps the word for help and VoiceOver.
struct QuickIcon: View {
    let symbol: String
    let title: String
    var tint: Color = Palette.ink
    @State private var hovering = false

    init(_ symbol: String, _ title: String, tint: Color = Palette.ink) {
        self.symbol = symbol
        self.title = title
        self.tint = tint
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 24, height: 22)
            .background(hovering ? Palette.wash : .clear, in: Capsule())
            .contentShape(Capsule())
            .help(title)
            .accessibilityLabel(title)
            .onHover { hovering = $0 }
    }
}

/// A small text action inside a row — Show, Copy, Remove.
struct QuickStyle: PrimitiveButtonStyle {
    var tint: Color = Palette.ink

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            // On one line, whatever room is left: in the narrow downloads
            // card, Resume, Retry and Remove broke in the middle of a word.
            configuration.label
                .font(.system(size: 11.5))
                .foregroundStyle(tint)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Palette.wash, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The actions at the foot of the Bookmarks and Extensions menus.
struct PopoverActionLabel: View {
    let symbol: String?
    let title: String
    @State private var hovering = false

    init(_ symbol: String?, _ title: String) {
        self.symbol = symbol
        self.title = title
    }

    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Palette.muted).frame(width: 14)
            } else {
                Spacer().frame(width: 14)
            }
            Text(title).font(.system(size: 12.5)).foregroundStyle(Palette.ink)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Palette.wash : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
