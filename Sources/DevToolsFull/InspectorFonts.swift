import AppKit
import Combine

@MainActor
protocol InspectorFontSource {
    var families: [String] { get }
    func italic(_ base: NSFont) -> NSFont
}

struct MacInspectorFonts: InspectorFontSource {
    var families: [String] { NSFontManager.shared.availableFontFamilies }

    func italic(_ base: NSFont) -> NSFont {
        NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    }
}

/// The dock and its detached window reuse the same catalogue. Styling
/// a console message must not enumerate the installed font families.
@MainActor
final class InspectorFonts: ObservableObject {
    private let source: any InspectorFontSource
    private(set) lazy var installed = source.families.sorted()

    init(source: any InspectorFontSource) {
        self.source = source
    }

    func italic(_ base: NSFont) -> NSFont {
        source.italic(base)
    }
}
