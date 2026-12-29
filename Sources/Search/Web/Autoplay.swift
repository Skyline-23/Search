import WebKit

/// Sites you let play sound by themselves, from the site card: Safari's
/// per-site Allow All Auto-Play (#223). Every other site follows Settings ›
/// Auto-play: Stop Media with Sound, the default, keeps sound waiting for a
/// click; Allow All Auto-Play lets every site play with its sound; Never
/// Auto-Play lets no site play by itself, whatever its card says. A site's
/// switch is remembered, as its zoom is, and never from a private tab.
///
/// WebKit takes it for each page as it loads, through the page's own
/// preferences, under a name outside the public framework — asked for
/// first, as `Muter` asks, so a WebKit without it only leaves the site
/// waiting for a click. Its values, checked on macOS 26: 0 the default,
/// 1 allow, 2 allow without sound, 3 deny.
struct Autoplay {
    let settings: UserDefaults
    private func key(_ host: String) -> String { "autoplay." + host }

    func allowed(_ host: String) -> Bool {
        settings.bool(forKey: key(host))
    }

    /// Off keeps nothing, as a site at the usual zoom keeps nothing.
    func set(_ on: Bool, for host: String) {
        if on {
            settings.set(true, forKey: key(host))
        } else {
            settings.removeObject(forKey: key(host))
        }
    }

    /// For a page about to load at `url`, in a view made with `made`:
    /// allowed to play, held to what Settings › Auto-play says now, or left
    /// alone. WebKit fixes `made` when the view is made, so a tab open
    /// before the choice moved — and a link opened from it, with a copy of
    /// its configuration — kept the old answer until it slept. The page's
    /// own policy says what the choice says instead, from its next load.
    func apply(to preferences: WKWebpagePreferences, for url: URL, shy: Bool,
                      made: WKAudiovisualMediaTypes) {
        let waits = settings.bool(forKey: Preferences.waitsKey)
        let all = !waits && settings.bool(forKey: Preferences.soundKey)
        let policy: Int
        if all || (!waits && !shy && url.host().map(allowed) == true) {
            policy = 1
        } else if waits, !made.contains(.video) {
            policy = 3
        } else if !waits, made != .audio {
            // Made under Never or Allow All: sound waits again.
            policy = 2
        } else {
            return
        }
        let set = NSSelectorFromString("_setAutoplayPolicy:")
        guard preferences.responds(to: set) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Int) -> Void
        unsafeBitCast(preferences.method(for: set), to: Setter.self)(preferences, set, policy)
    }
}
