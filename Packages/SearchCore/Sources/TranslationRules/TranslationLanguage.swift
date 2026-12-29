import Foundation
import NaturalLanguage

/// Language identity, presentation and per-block detection. Each detection
/// pass uses its own recognizer, even when multiple pages translate at once.
public enum TranslationLanguage {
    /// The language you read: the Mac's first preferred language.
    public static var reader: Locale.Language {
        Locale.Language(identifier: Locale.preferredLanguages.first ?? "en")
    }

    public static func preferredTarget(_ choice: String) -> Locale.Language {
        choice.isEmpty ? reader : Locale.Language(identifier: choice)
    }

    /// A language as Search's menus name it ("French"): in English, as the
    /// rest of the interface is.
    public static func name(_ code: String) -> String {
        let english = Locale(identifier: "en")
        let language = Locale.Language(identifier: code)
        if language.script != nil, let full = english.localizedString(forIdentifier: code) { return full }
        return english.localizedString(forLanguageCode: language.languageCode?.identifier ?? code) ?? code
    }

    /// How a language is kept and compared: its code, with its script
    /// where it has one of its own (zh-Hans), never its region.
    public static func code(_ language: Locale.Language) -> String {
        let base = language.languageCode?.identifier ?? language.minimalIdentifier
        if let script = language.script?.identifier, base == "zh" || base == "sr" { return "\(base)-\(script)" }
        return base
    }

    public static func same(_ a: Locale.Language, _ b: Locale.Language) -> Bool {
        guard a.languageCode == b.languageCode else { return false }
        guard let x = a.script, let y = b.script else { return true }
        return x == y
    }

    // MARK: - which language

    /// The automatic page check can call this from a UI actor. Run the
    /// recognizer on the generic executor, then recheck the page identity.
    #if compiler(>=6.2)
    @concurrent
    #endif
    public static func sample(_ text: String, hint: String?) async -> Locale.Language? {
        detect(text, hint: hint)
    }

    /// The page's language, from its words; the page's own lang attribute
    /// when the words don't say clearly.
    public static func detect(_ text: String, hint: String?) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let best = recognizer.languageHypotheses(withMaximum: 1).first
        if let best, best.key != .undetermined, best.value >= 0.5 || hint?.isEmpty != false {
            return Locale.Language(identifier: best.key.rawValue)
        }
        if let hint, !hint.isEmpty { return Locale.Language(identifier: hint) }
        return nil
    }

    /// Each block's own language where it is long enough to tell and says
    /// so clearly; the page's otherwise.
    public static func languages(of texts: [String], page: String) -> [String] {
        let recognizer = NLLanguageRecognizer()
        return texts.map { text in
            guard text.count >= 40 else { return page }
            recognizer.reset()
            recognizer.processString(text)
            guard let best = recognizer.languageHypotheses(withMaximum: 1).first,
                  best.key != .undetermined, best.value >= 0.8 else { return page }
            return code(Locale.Language(identifier: best.key.rawValue))
        }
    }
}
