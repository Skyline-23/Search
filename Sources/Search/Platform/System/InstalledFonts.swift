import CoreText
import Foundation

struct InstalledFonts: SiteFontCatalog {
    typealias Face = SiteFonts.Face

    /// The faces of the families named, those of the system left out: a page
    /// has them already.
    func faces(_ names: Set<String>) -> [Face] {
        let families = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        var faces: [Face] = []
        for family in families where names.contains(family.lowercased()) {
            let wanted = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
            let found = CTFontDescriptorCreateMatchingFontDescriptors(wanted, NSSet(object: kCTFontFamilyNameAttribute)) as? [CTFontDescriptor] ?? []
            for descriptor in found {
                guard let file = CTFontDescriptorCopyAttribute(descriptor, kCTFontURLAttribute) as? URL,
                      !file.path.hasPrefix("/System/") else { continue }
                let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
                let face = Face(family: family, file: file, weight: weight(of: font),
                                italic: CTFontGetSymbolicTraits(font).contains(.traitItalic))
                // A variable font is listed once for each of its named looks.
                if !faces.contains(face) { faces.append(face) }
            }
        }
        // The plain ones first, should they not all fit.
        return faces.sorted { rank($0) < rank($1) }
    }

    private func rank(_ face: Face) -> Int {
        let weight = face.weight.contains(" ") ? 400 : Int(face.weight) ?? 400
        return abs(weight - 400) + (face.italic ? 50 : 0)
    }

    private func weight(of font: CTFont) -> String {
        // 'wght'
        let axes = CTFontCopyVariationAxes(font) as? [[CFString: Any]] ?? []
        if let axis = axes.first(where: { ($0[kCTFontVariationAxisIdentifierKey] as? Int) == 0x7767_6874 }),
           let least = axis[kCTFontVariationAxisMinimumValueKey] as? Double,
           let most = axis[kCTFontVariationAxisMaximumValueKey] as? Double, least < most {
            return "\(max(1, Int(least))) \(min(1000, Int(most)))"
        }
        // The font's own word for it, 100 to 900 as CSS's.
        if let table = CTFontCopyTable(font, CTFontTableTag(kCTFontTableOS2), []) as Data?, table.count >= 6 {
            let own = Int(table[table.startIndex + 4]) << 8 | Int(table[table.startIndex + 5])
            if (1...1000).contains(own) { return "\(own)" }
        }
        return CTFontGetSymbolicTraits(font).contains(.traitBold) ? "700" : "400"
    }
}
