import AppKit
import WebKit

/// WebKit uses the process preference domain. Only the application adapter
/// should talk to that domain or change the shared spelling panel.
@MainActor
struct MacTextPreferences: TextSubstituting {
    let defaults: UserDefaults

    /// Before the first web view: where each starts, as what WebKit reads
    /// when nothing was chosen here. Registered, so kept in memory only and
    /// never written: a choice made in the menu stays the one that counts,
    /// and the Mac's setting is read afresh at each launch. Smart quotes and
    /// dashes used to be written off at every launch, which undid the menu;
    /// what was written then is off too, and is left as it is.
    func register() {
        var start: [String: Any] = [:]
        for kind in Substitution.allCases { start[kind.key] = kind.start }
        defaults.register(defaults: start)
    }

    /// Whether it's on in pages, asked of WebKit the way it is asked for a
    /// menu's tick. Without a web view yet, what WebKit will read.
    func isOn(_ kind: Substitution, in web: WKWebView?) -> Bool {
        guard let web, web.responds(to: kind.action) else { return defaults.bool(forKey: kind.key) }
        let item = NSMenuItem(title: "", action: kind.action, keyEquivalent: "")
        _ = web.validateUserInterfaceItem(item)
        return item.state == .on
    }

    /// Flipped for every page, through WebKit's own action; without a web
    /// view yet, written where WebKit will read it.
    func toggle(_ kind: Substitution, in web: WKWebView?) {
        if let web, web.responds(to: kind.action) {
            web.perform(kind.action, with: nil)
        } else {
            defaults.set(!isOn(kind, in: nil), forKey: kind.key)
        }
    }

    /// The Mac's own panel of them, as Show Substitutions opens it in Safari.
    func showPanel() {
        NSSpellChecker.shared.substitutionsPanel.orderFront(nil)
    }

    /// WebKit's text checker takes its orders from the app's standard
    /// defaults — the real ones, not the test suite, because it is WebKit
    /// reading them and not us. Text replacement, smart quotes and smart
    /// dashes are Edit › Substitutions' (see Substitutions.swift).
    func setAutocorrect(_ autocorrect: Bool) {
        defaults.set(autocorrect, forKey: Self.autocorrectKey)
    }

    static let autocorrectKey = "WebAutomaticSpellingCorrectionEnabled"

    /// Inline predictions are AppKit's, not WebKit's: a page view asks
    /// NSSpellChecker at each keystroke, which reads this from the app's
    /// own defaults before the Mac's global ones, and never caches it. So
    /// writing it here is absolute and takes effect at the next key, in
    /// every page, open or to come, in every profile (idea 842).
    /// With no choice made, nothing is written and whatever an earlier
    /// build wrote is taken out: AppKit then reads the Mac's own setting.
    func setPredictions(_ inlinePredictions: Bool?) {
        if let inlinePredictions {
            defaults.set(inlinePredictions, forKey: Self.inlinePredictionsKey)
        } else {
            defaults.removeObject(forKey: Self.inlinePredictionsKey)
        }
    }

    static let inlinePredictionsKey = "NSAutomaticInlinePredictionEnabled"

    /// The Mac's own "Show inline predictive text", on unless turned off.
    var macPredicts: Bool {
        defaults.persistentDomain(forName: UserDefaults.globalDomain)?[Self.inlinePredictionsKey] as? Bool ?? true
    }

    /// Once WebKit has read the default it keeps its own copy, for every
    /// page of the app, and the only way to change it is its own toggle
    /// (what Safari's menu sends): a flip, not a value. It used to be flipped
    /// when the default disagreed with the choice, and that is what turned
    /// autocorrect on when it was switched off (idea 743): the default can
    /// change without WebKit reading it again — written by another Search
    /// sharing the app's defaults, or with no page view to flip — and from
    /// then on every flip went the wrong way while the menu's tick said
    /// otherwise. So the guess goes: the default is cleared, WebKit flips
    /// and writes back where it now stands, and flips once more if that
    /// isn't `on`. Any page view will do, since the switch is the app's;
    /// with none open, one made for the purpose and let go.
    func switchAutocorrect(_ on: Bool, page: WKWebView?) {
        let toggle = NSSelectorFromString("toggleAutomaticSpellingCorrection:")
        let web = page ?? WKWebView(frame: .zero)
        if web.responds(to: toggle) {
            defaults.removeObject(forKey: Self.autocorrectKey)
            web.perform(toggle, with: nil)
            if let now = defaults.object(forKey: Self.autocorrectKey) as? Bool, now != on {
                web.perform(toggle, with: nil)
            }
        }
        setAutocorrect(on)
    }
}
